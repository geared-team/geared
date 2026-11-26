defmodule Geared.Repo.Migrations.AddAnalyticsIndexes do
  use Ecto.Migration

  # The indexes build without a lock on writes, so ingest goes on during
  # the migration.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    # Ranges of time over all kinds, the first event and retention.
    create index(:events, [:time], concurrently: true)

    # The sessions of one kind, such as the sessions with a commit, and
    # the rows of one kind for a list of sessions, in time order.
    create index(:events, [:kind, :session_id, :time], concurrently: true)

    # Joins from pull request links to the pull requests.
    create index(:events, ["(data->>'url')"],
             name: :events_pull_request_url_index,
             where: "kind = 'pull_request'",
             concurrently: true
           )

    # The pages of one team and of one person.
    create index(:events, ["(attributes->>'team.name')", :time],
             name: :events_team_time_index,
             concurrently: true
           )

    create index(
             :events,
             [
               "coalesce(attributes->>'user.email', attributes->>'user.account_id', attributes->>'user.id')",
               :time
             ],
             name: :events_person_time_index,
             concurrently: true
           )

    create index(:metric_points, [:time], concurrently: true)
  end
end
