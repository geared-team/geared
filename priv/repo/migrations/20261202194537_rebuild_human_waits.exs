defmodule Geared.Repo.Migrations.RebuildHumanWaits do
  use Ecto.Migration

  # Human time goes back to the wait rule (`Geared.Analytics.Timing`): no
  # lead-in before each prompt, and a wait counts only when it is 15
  # minutes or less. The stored `session_spans` and the `human_end` of
  # `session_turns` change again, so the rollup job builds all stored rows
  # again from `backfill_before` (docs/rollups.md, section 9).
  def up do
    execute """
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """
  end

  def down, do: :ok
end
