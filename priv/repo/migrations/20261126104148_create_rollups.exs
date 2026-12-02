defmodule Geared.Repo.Migrations.CreateRollups do
  use Ecto.Migration

  # The rollup tables of docs/rollups.md. `Geared.Rollups` fills them: the
  # job builds the rows of the queued sessions again, and fills the history
  # in time batches (`rollup_state.backfill_before`), while ingest goes on.
  def up do
    alter table(:session_facts) do
      add :person, :text
      add :root, :text
      add :thread_type, :text
      add :acted, :boolean
      add :hooked, :boolean
      add :committed, :boolean
      add :delivered, :boolean
    end

    create index(:session_facts, [:root], where: "root IS NOT NULL")

    # The new facts of the existing rows. Rows are only added, and readers
    # merge the rows of a session, so the old rows can stay. A frozen copy of
    # Geared.Activity.SessionFacts.rebuild/0 at the time of this migration,
    # so a later fact of that module does not break this migration.
    flush()

    execute("""
    WITH n AS (
      SELECT session_id, max(agent) AS agent, max(team) AS team, max(otel_team) AS otel_team, max(otel_person) AS otel_person, min(first_at) AS first_at, bool_or(headless) AS headless, max(person) AS person, max(root) AS root, max(thread_type) AS thread_type, bool_or(acted) AS acted, bool_or(hooked) AS hooked, bool_or(committed) AS committed, bool_or(delivered) AS delivered
      FROM (
        SELECT session_id, agent, attributes->>'team.name' AS team,
          CASE WHEN source = 'otel' THEN attributes->>'team.name' END AS otel_team,
          CASE WHEN source = 'otel' THEN coalesce(attributes->>'user.email', attributes->>'user.account_id', attributes->>'user.id') END AS otel_person,
          CASE WHEN kind NOT IN ('permission_mode', 'notification', 'permission_request', 'tool_failure', 'session_end', 'interrupt', 'agent_response') THEN time END AS first_at,
          CASE WHEN source = 'otel' THEN (attributes->>'query_source' = 'sdk' OR attributes->>'originator' = 'codex_exec' OR attributes->>'service.name' = 'codex_exec') ELSE (data->>'is_background_agent')::boolean END AS headless,
          coalesce(attributes->>'user.email', attributes->>'user.account_id', attributes->>'user.id') AS person, NULL AS root, NULL AS thread_type,
          source = 'otel' AND kind = 'tool_decision' AND data->>'decided_by' = 'user' AS acted,
          kind = 'tool_size' AS hooked, kind = 'commit' AS committed,
          kind IN ('commit', 'pull_request') AS delivered
        FROM events WHERE session_id IS NOT NULL AND true
        UNION ALL
        SELECT data->>'agent_id', NULL, NULL, NULL, NULL, NULL, NULL, NULL, session_id,
          data->>'agent_type', NULL, NULL, NULL, NULL
        FROM events
        WHERE kind IN ('subagent_start', 'subagent_stop') AND data->>'own_session' IS NOT NULL
          AND data->>'agent_id' IS NOT NULL AND session_id IS NOT NULL AND true
        UNION ALL
        SELECT session_id, agent, attributes->>'team.name', NULL, NULL, NULL, NULL, NULL, NULL,
          NULL, measure = 'human_seconds' AND value > 0, NULL, NULL, NULL
        FROM metric_points WHERE session_id IS NOT NULL AND true
      ) raw
      GROUP BY session_id
    ), o AS (SELECT session_id, max(agent) AS agent, max(team) AS team, max(otel_team) AS otel_team, max(otel_person) AS otel_person, min(first_at) AS first_at, bool_or(headless) AS headless, max(person) AS person, max(root) AS root, max(thread_type) AS thread_type, bool_or(acted) AS acted, bool_or(hooked) AS hooked, bool_or(committed) AS committed, bool_or(delivered) AS delivered
    FROM session_facts WHERE session_id IN (SELECT session_id FROM n)
    GROUP BY session_id
    )
    INSERT INTO session_facts (session_id, agent, team, otel_team, otel_person, first_at, headless, person, root, thread_type, acted, hooked, committed, delivered)
    SELECT n.session_id, greatest(n.agent, o.agent), greatest(n.team, o.team), greatest(n.otel_team, o.otel_team), greatest(n.otel_person, o.otel_person), least(n.first_at, o.first_at), greatest(n.headless, o.headless), greatest(n.person, o.person), greatest(n.root, o.root), greatest(n.thread_type, o.thread_type), greatest(n.acted, o.acted), greatest(n.hooked, o.hooked), greatest(n.committed, o.committed), greatest(n.delivered, o.delivered)
    FROM n LEFT JOIN o ON o.session_id = n.session_id
    WHERE o.session_id IS NULL
      OR greatest(n.agent, o.agent) IS DISTINCT FROM o.agent
      OR greatest(n.team, o.team) IS DISTINCT FROM o.team
      OR greatest(n.otel_team, o.otel_team) IS DISTINCT FROM o.otel_team
      OR greatest(n.otel_person, o.otel_person) IS DISTINCT FROM o.otel_person
      OR least(n.first_at, o.first_at) IS DISTINCT FROM o.first_at
      OR greatest(n.headless, o.headless) IS DISTINCT FROM o.headless
      OR greatest(n.person, o.person) IS DISTINCT FROM o.person
      OR greatest(n.root, o.root) IS DISTINCT FROM o.root
      OR greatest(n.thread_type, o.thread_type) IS DISTINCT FROM o.thread_type
      OR greatest(n.acted, o.acted) IS DISTINCT FROM o.acted
      OR greatest(n.hooked, o.hooked) IS DISTINCT FROM o.hooked
      OR greatest(n.committed, o.committed) IS DISTINCT FROM o.committed
      OR greatest(n.delivered, o.delivered) IS DISTINCT FROM o.delivered
    """)

    create table(:rollup_queue) do
      add :session_id, :text, null: false
    end

    create index(:rollup_queue, [:session_id])

    create table(:rollup_state, primary_key: false) do
      add :id, :integer, primary_key: true
      add :backfill_before, :utc_datetime_usec
    end

    execute """
    INSERT INTO rollup_state (id, backfill_before)
    SELECT 1, CASE WHEN EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points)
      THEN date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour' END
    """

    create table(:session_hours, primary_key: false) do
      session_columns()
      add :hour, :utc_datetime_usec, null: false
      add :interactive, :boolean, null: false
      add :committed, :boolean, null: false
      add :delivered, :boolean, null: false
      add :project, :text
      add :events, :integer, null: false
      add :points, :integer, null: false
      add :first, :utc_datetime_usec
      add :last, :utc_datetime_usec
      add :requests, :integer, null: false
      add :priced, :integer, null: false
      add :cost, :float
      add :estimated_cost, :float
      add :input_tokens, :bigint, null: false
      add :output_tokens, :bigint, null: false
      add :cache_read_tokens, :bigint, null: false
      add :cache_creation_tokens, :bigint, null: false
      add :api_errors, :integer, null: false
      add :tool_calls, :integer, null: false
      add :tool_failures, :integer, null: false
      add :edit_calls, :integer, null: false
      add :shell_calls, :integer, null: false
      add :web_calls, :integer, null: false
      add :approvals, :integer, null: false
      add :commits, :integer, null: false

      add :m_commits, :float, null: false
      add :m_human_seconds, :float, null: false
    end

    hour_indexes(:session_hours)

    create table(:session_hour_models, primary_key: false) do
      session_columns()
      add :hour, :utc_datetime_usec, null: false
      add :model, :text
      add :thread, :text, null: false
      add :agent_type, :text
      add :age, :integer
      add :requests, :integer, null: false
      add :priced, :integer, null: false
      add :cost, :float
      add :input_tokens, :bigint, null: false
      add :output_tokens, :bigint, null: false
      add :cache_read_tokens, :bigint, null: false
      add :cache_creation_tokens, :bigint, null: false
      add :split_input, :float, null: false
      add :split_cache_read, :float, null: false
      add :split_cache_write, :float, null: false
      add :split_output, :float, null: false
      add :unpriced, :float, null: false
    end

    hour_indexes(:session_hour_models)

    create table(:session_hour_tools, primary_key: false) do
      session_columns()
      add :hour, :utc_datetime_usec, null: false
      add :hooked, :boolean, null: false
      add :tool, :text
      add :skill, :text
      add :calls, :integer, null: false
      add :failures, :integer, null: false
      add :result_calls, :integer, null: false
      add :result_bytes, :bigint, null: false
      add :size_calls, :integer, null: false
      add :size_bytes, :bigint, null: false
    end

    hour_indexes(:session_hour_tools)

    create table(:session_hour_decisions, primary_key: false) do
      session_columns()
      add :hour, :utc_datetime_usec, null: false
      add :tool, :text
      add :command, :text
      add :decisions, :integer, null: false
      add :by_user, :integer, null: false
      add :rejected, :integer, null: false
      add :automatic, :integer, null: false
    end

    hour_indexes(:session_hour_decisions)

    create table(:session_turns, primary_key: false) do
      session_columns()
      add :interactive, :boolean, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec, null: false
      add :next_at, :utc_datetime_usec
      add :human_end, :utc_datetime_usec, null: false
      add :short, :boolean, null: false
    end

    create index(:session_turns, [:human_end])
    create index(:session_turns, [:session_id])

    create table(:session_spans, primary_key: false) do
      session_columns()
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec, null: false
    end

    create index(:session_spans, [:ended_at])
    create index(:session_spans, [:session_id])

    create table(:session_savings, primary_key: false) do
      session_columns()
      add :hour, :utc_datetime_usec, null: false
      add :rule, :text, null: false
      add :label, :text
      add :usd, :float, null: false
      add :entries, :integer, null: false
    end

    hour_indexes(:session_savings)
  end

  def down do
    for t <-
          ~w(session_savings session_spans session_turns session_hour_decisions session_hour_tools session_hour_models session_hours rollup_state rollup_queue)a,
        do: drop(table(t))

    drop index(:session_facts, [:root])

    alter table(:session_facts) do
      for c <- ~w(person root thread_type acted hooked committed delivered)a, do: remove(c)
    end
  end

  defp session_columns do
    add :session_id, :text, null: false
    add :root, :text, null: false
    add :agent, :text
    add :team, :text
    add :person, :text
  end

  defp hour_indexes(table) do
    create index(table, [:hour])
    create index(table, [:session_id])
  end
end
