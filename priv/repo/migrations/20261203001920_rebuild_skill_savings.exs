defmodule Geared.Repo.Migrations.RebuildSkillSavings do
  use Ecto.Migration

  # The `:skills` rule of `Geared.Analytics.Savings` takes the size of a
  # skill from `body_bytes` of the skill list, not from the Skill tool
  # result. The stored `session_savings` rows change, so the rollup job
  # builds all stored rows again from `backfill_before` (docs/rollups.md,
  # section 9).
  def up do
    execute """
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """
  end

  def down, do: :ok
end
