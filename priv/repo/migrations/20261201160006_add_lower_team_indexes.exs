defmodule Geared.Repo.Migrations.AddLowerTeamIndexes do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Team names that differ only in case are one team, so the team filter
  # compares lower(team.name) (Geared.Analytics.Query.team_keys/1). The
  # index on the exact name has no reader any more. Two teams cannot have
  # names that differ only in case.
  def up do
    create index(:events, ["(lower(attributes->>'team.name'))", :time],
             name: :events_team_lower_time_index,
             concurrently: true
           )

    drop index(:events, [], name: :events_team_time_index, concurrently: true)

    create unique_index(:teams, ["(lower(name))"],
             name: :teams_lower_name_index,
             concurrently: true
           )

    drop index(:teams, [:name], name: :teams_name_index, concurrently: true)
  end

  def down do
    create unique_index(:teams, [:name], name: :teams_name_index, concurrently: true)
    drop index(:teams, [], name: :teams_lower_name_index, concurrently: true)

    create index(:events, ["(attributes->>'team.name')", :time],
             name: :events_team_time_index,
             concurrently: true
           )

    drop index(:events, [], name: :events_team_lower_time_index, concurrently: true)
  end
end
