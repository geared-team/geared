defmodule Geared.Instance do
  @moduledoc "The public addresses and display settings for this installation."
  use Ecto.Schema
  import Ecto.Changeset, except: [change: 2]
  import Ecto.Query
  alias Geared.{Repo, Accounts.User}

  @primary_key {:id, :integer, default: 1}
  schema "instance_settings" do
    field :raw_days, :integer, virtual: true
    field :name, :string
    field :base_url, :string
    field :ingest_url, :string
    field :timezone, :string
    timestamps(type: :utc_datetime)
  end

  def setting, do: Repo.get(__MODULE__, 1) || %__MODULE__{}

  # Date bucketing runs in many queries on each page. Only share committed
  # settings on a running server, never a test sandbox's transaction.
  defp current do
    if Application.get_env(:geared, :boot_steps, true) do
      :persistent_term.get({__MODULE__, Geared.Tenant.id()}, nil) || refresh()
    else
      %__MODULE__{}
    end
  end

  defp refresh do
    row = setting()
    :persistent_term.put({__MODULE__, Geared.Tenant.id()}, row)
    row
  end

  def overrides do
    %{
      name: Application.get_env(:geared, :instance_name),
      base_url: Application.get_env(:geared, :base_url),
      ingest_url: Application.get_env(:geared, :ingest_url),
      timezone: Application.get_env(:geared, :timezone)
    }
  end

  def name, do: overrides().name || current().name
  def timezone, do: overrides().timezone || current().timezone || "Etc/UTC"
  def base_url, do: overrides().base_url || current().base_url || GearedWeb.Endpoint.url()

  def download_url(uri), do: overrides().base_url || current().base_url || origin(uri)

  def server_url(uri) do
    overrides().ingest_url || current().ingest_url || overrides().base_url ||
      current().base_url || origin(uri)
  end

  def origin(uri) do
    uri
    |> Map.merge(%{path: nil, query: nil, fragment: nil, userinfo: nil})
    |> then(&if(&1.host == "localhost", do: %{&1 | host: "127.0.0.1"}, else: &1))
    |> URI.to_string()
  end

  def change(row, attrs, managed \\ overrides()) do
    editable = for {key, nil} <- managed, do: key

    row
    |> cast(attrs, editable)
    |> validate_length(:name, max: 80)
    |> validate_format(:name, ~r/\A[^[:cntrl:]]+\z/)
    |> validate_address(:base_url)
    |> validate_address(:ingest_url)
    |> validate_change(:timezone, fn key, zone ->
      if byte_size(zone) <= 100 and not String.contains?(zone, <<0>>) and
           Repo.exists?(from z in "pg_timezone_names", where: z.name == ^zone),
         do: [],
         else: [{key, "Use a time zone such as America/Sao_Paulo."}]
    end)
  end

  defp validate_address(changeset, key) do
    changeset
    |> update_change(key, fn value -> if value, do: String.trim_trailing(value, "/") end)
    |> validate_length(key, max: 255)
    |> validate_change(key, fn field, value ->
      uri = URI.parse(value)

      if value =~ ~r{\Ahttps?://(?:[A-Za-z0-9.-]+|\[[0-9a-fA-F:]+\])(?::[0-9]+)?\z} and
           uri.port in 1..65_535 and
           (uri.scheme == "https" or uri.host in ["localhost", "127.0.0.1", "::1"]),
         do: [],
         else: [{field, "Use an HTTPS address without a path. HTTP works on localhost."}]
    end)
  end

  def save(actor, attrs) do
    result =
      Repo.transact(fn ->
        unless Repo.one(
                 from u in User, where: u.id == ^actor.id and u.role == "admin", lock: "FOR SHARE"
               ) do
          Repo.rollback(:forbidden)
        end

        Repo.query!("LOCK TABLE instance_settings IN SHARE ROW EXCLUSIVE MODE")
        changeset = change(setting(), attrs)

        with {:ok, changeset} <- initial_retention(changeset, attrs),
             {:ok, row} <- Repo.insert_or_update(changeset) do
          fields = changeset.changes |> Map.keys() |> Enum.sort()
          if fields != [], do: audit(actor, "Changed " <> Enum.join(fields, ", "))
          {:ok, row}
        end
      end)

    if match?({:ok, _}, result) and Application.get_env(:geared, :boot_steps, true), do: refresh()
    result
  end

  defp initial_retention(changeset, %{"raw_days" => days}) do
    setting = Geared.Retention.setting()

    if setting.id || days in [nil, ""] do
      {:ok, changeset}
    else
      case Geared.Retention.save_setting(%{"raw_days" => days}) do
        {:ok, row} ->
          {:ok, put_change(changeset, :raw_days, row.raw_days)}

        {:error, invalid} ->
          {message, opts} = Keyword.fetch!(invalid.errors, :raw_days)

          {:error,
           add_error(
             %{changeset | params: Map.put(changeset.params, "raw_days", days)},
             :raw_days,
             message,
             opts
           )}
      end
    end
  end

  defp initial_retention(changeset, _), do: {:ok, changeset}

  def audit(actor, action, opts \\ []) do
    Repo.insert_all(
      "instance_audit",
      [
        %{actor_id: actor && actor.id, action: action, inserted_at: DateTime.utc_now(:second)}
      ],
      opts
    )

    :ok
  end

  def recent do
    Repo.all(
      from a in "instance_audit",
        left_join: u in User,
        on: a.actor_id == u.id,
        order_by: [desc: a.id],
        limit: 50,
        select: %{
          id: a.id,
          email: u.email,
          action: a.action,
          time: type(a.inserted_at, :utc_datetime)
        }
    )
  end
end
