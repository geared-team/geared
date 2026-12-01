defmodule Geared.Repo.Migrations.AddLowerTeamNameIndexToEvents do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Team names that differ only in case are one team, so the team filter
  # compares lower(team.name) (Geared.Analytics.Query.team_keys/1). The
  # index on the exact name has no reader any more.
  def up do
    create_if_not_exists index(:events, ["(lower(attributes->>'team.name'))", :time],
                           name: :events_team_lower_time_index,
                           concurrently: true
                         )

    drop_if_exists index(:events, [], name: :events_team_time_index, concurrently: true)
  end

  def down do
    create_if_not_exists index(:events, ["(attributes->>'team.name')", :time],
                           name: :events_team_time_index,
                           concurrently: true
                         )

    drop_if_exists index(:events, [], name: :events_team_lower_time_index, concurrently: true)
  end
end
