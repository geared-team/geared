defmodule Geared.Rollups.State do
  @moduledoc "Tracks the rollup version, refresh time and backfill progress for the current tenant."

  use Ecto.Schema
  import Ecto.Query
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Repo

  schema "rollup_state" do
    field :version, :integer
    field :prices, :string
    field :signals_ready, :boolean
    field :backfill_before, :utc_datetime_usec
    field :refreshed_at, :utc_datetime_usec
  end

  def current, do: from(s in __MODULE__, where: s.id == 1)

  def mark_refreshed do
    from(s in current(),
      update: [set: [refreshed_at: fragment("clock_timestamp() AT TIME ZONE 'UTC'")]]
    )
    |> Repo.update_all([])
  end

  def restart_backfill do
    from(s in current(),
      where: exists(from e in Event, select: 1) or exists(from p in MetricPoint, select: 1),
      update: [
        set: [
          backfill_before:
            fragment("date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'")
        ]
      ]
    )
    |> Repo.update_all([])
  end

  def advance_backfill(since) do
    older =
      from s in current(),
        where:
          exists(from e in Event, where: e.time < ^since, select: 1) or
            exists(from p in MetricPoint, where: p.time < ^since, select: 1)

    next = if Repo.exists?(older), do: since
    Repo.update_all(current(), set: [backfill_before: next])
    if next, do: :more, else: :done
  end

  def status do
    from(s in current(),
      select: %{
        refreshed_at: s.refreshed_at,
        pending?:
          not s.signals_ready or not is_nil(s.backfill_before) or
            exists(from q in "rollup_queue", select: 1) or
            exists(from c in "rollup_changes", select: 1)
      }
    )
    |> Repo.one!()
  end
end
