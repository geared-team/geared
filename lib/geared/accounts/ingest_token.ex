defmodule Geared.Accounts.IngestToken do
  @moduledoc """
  A token that agents send in `Authorization: Bearer <token>`. Geared
  stores only a SHA-256 hash of it. A token belongs to the org, to a team or
  to a person. A team token sets the team of its data, and a person token
  sets the person (`Geared.Accounts.ingest_stamp/1`). An org token keeps
  what the agent sends.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Geared.Accounts.{Team, User}

  schema "ingest_tokens" do
    field :name, :string
    field :token_hash, :binary, redact: true
    field :revoked_at, :utc_datetime
    field :last_used_at, :utc_datetime
    # `org`, `team` or `person`. It stays when the database clears the
    # user of a removed person.
    field :kind, :string, default: "org"
    belongs_to :team, Team
    belongs_to :user, User

    timestamps(type: :utc_datetime)
  end

  @doc """
  A new token for `owner`: nil for the org, a `%Team{}` or a `%User{}`.
  Returns the token in clear text and the changeset.
  """
  def build(owner, attrs) do
    secret = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    token = prefix() <> secret

    changeset =
      %__MODULE__{token_hash: hash(token)}
      |> owned_by(owner)
      |> cast(attrs, [:name])
      |> update_change(:name, &String.trim/1)
      |> validate_required([:name])
      |> validate_length(:name, max: 80, count: :graphemes)
      |> foreign_key_constraint(:user_id)

    {token, changeset}
  end

  defp owned_by(token, nil), do: token
  defp owned_by(token, %Team{id: id}), do: %{token | team_id: id, kind: "team"}
  defp owned_by(token, %User{id: id}), do: %{token | user_id: id, kind: "person"}

  if Application.compile_env(:geared, :cloud) do
    defp prefix do
      case Geared.Tenant.id() do
        nil -> "gt_"
        id -> "gto_#{id}_"
      end
    end
  else
    defp prefix, do: "gt_"
  end

  def route(nil), do: {:ok, nil}
  def route("gt_" <> _secret), do: {:ok, nil}

  if Application.compile_env(:geared, :cloud) do
    def route("gto_" <> rest) do
      with [_, digits] <- Regex.run(~r/\A([1-9][0-9]{0,18})_[A-Za-z0-9_-]{43}\z/, rest),
           id = String.to_integer(digits),
           true <- id <= 9_223_372_036_854_775_807,
           true <- GearedCloud.Storage.exists?(id) do
        {:ok, id}
      else
        _ -> :error
      end
    end
  end

  def route(_), do: :error

  def hash(token), do: :crypto.hash(:sha256, token)
end
