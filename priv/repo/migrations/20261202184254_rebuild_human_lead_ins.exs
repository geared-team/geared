defmodule Geared.Repo.Migrations.RebuildHumanLeadIns do
  use Ecto.Migration

  # Human time counts the 15 minutes before each human action
  # (`Geared.Analytics.Timing`), so the stored `session_spans` and the
  # `human_end` of `session_turns` change. The rollup job builds all stored
  # rows again from `backfill_before` (docs/rollups.md, section 9). Until
  # then, the pages read the older hours from raw rows.
  def up do
    execute """
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """
  end

  def down, do: :ok
end
