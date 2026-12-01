defmodule Geared.Repo.Migrations.CreateSessionHourPrompts do
  use Ecto.Migration

  # One row for each permission prompt that a person answered, with the
  # time that the agent waited for the answer (`Geared.Rollups`,
  # `session_hour_prompts`). The rollup job builds all stored rows again
  # from `backfill_before` (docs/rollups.md, section 9). Until then, the
  # pages read the older hours from raw rows.
  def up do
    create table(:session_hour_prompts, primary_key: false) do
      add :session_id, :text, null: false
      add :root, :text, null: false
      add :agent, :text
      add :team, :text
      add :person, :text
      add :hour, :utc_datetime_usec, null: false
      add :tool, :text
      add :command, :text
      add :decision, :text
      add :wait, :float
    end

    create index(:session_hour_prompts, [:hour])
    create index(:session_hour_prompts, [:session_id])

    execute """
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """
  end

  def down do
    drop table(:session_hour_prompts)
  end
end
