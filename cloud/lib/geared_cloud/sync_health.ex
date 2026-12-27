defmodule GearedCloud.SyncHealth do
  @moduledoc "The latest GitHub sync result and the last successful sync for the selected organization."
  use Ecto.Schema
  alias Geared.{Repo, Tenant}

  @schema_prefix "public"
  @primary_key {:org_id, :integer, autogenerate: false}
  schema "github_sync_health" do
    field :outcome, Ecto.Enum, values: [:success, :failed, :partial]
    field :last_success_at, :utc_datetime_usec
  end

  def subscribe do
    Phoenix.PubSub.subscribe(Geared.PubSub, topic(Tenant.id()))
  end

  defp topic(id) when is_integer(id), do: "github_sync_health:#{id}"

  @spec current() :: %{
          outcome: :never | :success | :failed | :partial,
          last_success_at: DateTime.t() | nil
        }
  def current do
    row = if id = Tenant.id(), do: Tenant.run(nil, fn -> Repo.get(__MODULE__, id) end)

    case row do
      nil -> %{outcome: :never, last_success_at: nil}
      row -> Map.take(row, [:outcome, :last_success_at])
    end
  end

  def track(sync) do
    case Tenant.id() do
      nil -> sync.()
      id -> track(id, sync)
    end
  end

  defp track(id, sync) do
    sync.()
  rescue
    error ->
      record(id, :failed)
      reraise error, __STACKTRACE__
  else
    result ->
      record(id, outcome(result))
      result
  end

  defp outcome(%{errors: []}), do: :success
  defp outcome(%{fetched: 0, commit_links: 0}), do: :failed
  defp outcome(_), do: :partial

  defp record(id, outcome) do
    changes =
      case outcome do
        :success -> %{outcome: :success, last_success_at: DateTime.utc_now()}
        _ -> %{outcome: outcome}
      end

    row = struct!(%__MODULE__{org_id: id}, changes)

    Tenant.run(nil, fn ->
      Repo.insert!(row, on_conflict: {:replace, Map.keys(changes)}, conflict_target: :org_id)
    end)

    Phoenix.PubSub.broadcast(Geared.PubSub, topic(id), :github_sync_updated)
  end
end
