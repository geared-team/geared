defmodule Geared.Repo.Migrations.CreateSessionFacts do
  use Ecto.Migration

  def up do
    # Rows are only added. Geared.Activity.SessionFacts.merged/0 combines
    # the rows of each session.
    create table(:session_facts, primary_key: false) do
      add :session_id, :text, null: false
      add :agent, :text
      add :team, :text
      add :otel_team, :text
      add :otel_person, :text
      add :first_at, :utc_datetime_usec
      add :headless, :boolean
    end

    create index(:session_facts, [:session_id])

    # The facts of all raw rows. A frozen copy of the query of
    # Geared.Activity.SessionFacts.rebuild/0 at the time of this migration,
    # so a later change of that module does not change this migration. The
    # table is empty here, so the copy has no join to the stored facts.
    execute("""
    INSERT INTO session_facts (session_id, agent, team, otel_team, otel_person, first_at, headless)
    SELECT session_id, max(agent), max(team), max(otel_team), max(otel_person), min(first_at),
      bool_or(headless)
    FROM (
      SELECT session_id, agent, attributes->>'team.name' AS team,
        CASE WHEN source = 'otel' THEN attributes->>'team.name' END AS otel_team,
        CASE WHEN source = 'otel'
          THEN coalesce(attributes->>'user.email', attributes->>'user.account_id', attributes->>'user.id')
        END AS otel_person,
        CASE WHEN kind IS NOT NULL THEN time END AS first_at,
        CASE WHEN source = 'otel' THEN
          (attributes->>'query_source' = 'sdk' OR attributes->>'originator' = 'codex_exec'
            OR attributes->>'service.name' = 'codex_exec')
        END AS headless
      FROM events WHERE session_id IS NOT NULL
      UNION ALL
      SELECT session_id, agent, attributes->>'team.name', NULL, NULL, NULL, NULL
      FROM metric_points WHERE session_id IS NOT NULL
    ) raw
    GROUP BY session_id
    """)
  end

  def down, do: drop(table(:session_facts))
end
