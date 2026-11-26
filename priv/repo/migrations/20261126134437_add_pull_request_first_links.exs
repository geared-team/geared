defmodule Geared.Repo.Migrations.AddPullRequestFirstLinks do
  use Ecto.Migration

  def up do
    # The earliest `pull_request` event of each pull request.
    # Geared.Outcomes.refresh_first_links/1 keeps them current.
    alter table(:pull_requests) do
      add :first_session_id, :text
      add :first_agent, :text
      add :first_linked_at, :utc_datetime_usec
    end

    # A frozen copy of the query of Geared.Outcomes.refresh_first_links/1,
    # for all pull requests. Retention keeps the `pull_request` events.
    execute("""
    UPDATE pull_requests p
    SET first_session_id = l.session_id, first_agent = l.agent, first_linked_at = l.time
    FROM (
      SELECT DISTINCT ON (data->>'url') data->>'url' AS url, session_id, agent, time
      FROM events WHERE kind = 'pull_request'
      ORDER BY data->>'url', time, id
    ) l
    WHERE p.url = l.url
    """)
  end

  def down do
    alter table(:pull_requests) do
      remove :first_session_id
      remove :first_agent
      remove :first_linked_at
    end
  end
end
