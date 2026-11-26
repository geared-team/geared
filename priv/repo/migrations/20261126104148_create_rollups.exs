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
    # merge the rows of a session, so the old rows can stay.
    flush()
    Geared.Activity.SessionFacts.rebuild()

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
