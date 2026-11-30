defmodule Geared.Repo.Migrations.RebuildCostSplit do
  use Ecto.Migration

  # `session_hour_models` splits only the stored cost of a request by token
  # type. A request without a stored cost no longer gets the list price of
  # its model. The rollup job builds all stored rows again from
  # `backfill_before` (docs/rollups.md, section 9). Until then, the pages
  # read the older hours from raw rows.
  def up do
    execute """
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """
  end

  def down, do: :ok
end
