defmodule Geared.Repo.Migrations.SplitPermissionRejects do
  use Ecto.Migration

  # `session_hour_decisions` splits each decision by who decided (a person
  # or a rule) and how (approve or reject). `automatic` now counts only the
  # approvals by a rule. The rollup job builds all stored rows again from
  # `backfill_before` (docs/rollups.md, section 9). Until then, the pages
  # read the older hours from raw rows.
  def up do
    alter table(:session_hour_decisions) do
      remove :rejected
      add :rejected_by_user, :integer, null: false, default: 0
      add :rejected_by_rule, :integer, null: false, default: 0
    end

    execute """
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """
  end

  def down do
    alter table(:session_hour_decisions) do
      remove :rejected_by_user
      remove :rejected_by_rule
      add :rejected, :integer, null: false, default: 0
    end

    execute """
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """
  end
end
