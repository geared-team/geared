defmodule Geared.Repo.Migrations.CreateSessionDays do
  use Ecto.Migration

  # The `session_hours` rows of each session and UTC day, merged. Pages
  # read the whole days of a window from this table (docs/rollups.md).
  def up do
    create table(:session_days, primary_key: false) do
      add :session_id, :text, null: false
      add :root, :text, null: false
      add :agent, :text
      add :team, :text
      add :person, :text
      add :day, :date, null: false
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

    create index(:session_days, [:day])
    create index(:session_days, [:session_id])

    # A frozen copy of the day query of Geared.Rollups.refresh/1, for all
    # stored hours, so no second backfill is necessary.
    execute("""
    INSERT INTO session_days (session_id, root, agent, team, person, interactive, committed,
      delivered, day, project, events, first, last, requests, priced, cost, estimated_cost,
      input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens, api_errors,
      tool_calls, tool_failures, edit_calls, shell_calls, web_calls, approvals, commits, points,
      m_commits, m_human_seconds)
    SELECT session_id, root, agent, team, person, interactive, committed, delivered, hour::date,
      max(project), sum(events), min(first), max(last), sum(requests), sum(priced), sum(cost),
      sum(estimated_cost), sum(input_tokens), sum(output_tokens), sum(cache_read_tokens),
      sum(cache_creation_tokens), sum(api_errors), sum(tool_calls), sum(tool_failures),
      sum(edit_calls), sum(shell_calls), sum(web_calls), sum(approvals), sum(commits),
      sum(points), sum(m_commits), sum(m_human_seconds)
    FROM session_hours
    GROUP BY session_id, root, agent, team, person, interactive, committed, delivered, hour::date
    """)
  end

  def down do
    drop table(:session_days)
  end
end
