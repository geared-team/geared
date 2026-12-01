defmodule Geared.Repo.Migrations.MakeTeamNamesUniqueWithoutCase do
  use Ecto.Migration

  # Team names that differ only in case are one team, so two teams cannot
  # have such names. Before the index, the teams with the same lower name
  # become one team: the admin team, else the oldest. It gets the members
  # and the ingest tokens of the others.

  @duplicates """
  SELECT id, keep FROM (
    SELECT id, first_value(id) OVER (PARTITION BY lower(name) ORDER BY admin_made DESC, id) AS keep
    FROM teams
  ) g
  WHERE id <> keep
  """

  def up do
    execute """
    INSERT INTO team_members (team_id, user_id)
    SELECT d.keep, m.user_id FROM team_members m JOIN (#{@duplicates}) d ON d.id = m.team_id
    ON CONFLICT DO NOTHING
    """

    execute "UPDATE ingest_tokens t SET team_id = d.keep FROM (#{@duplicates}) d WHERE t.team_id = d.id"
    execute "DELETE FROM teams WHERE id IN (SELECT id FROM (#{@duplicates}) d)"

    create unique_index(:teams, ["(lower(name))"], name: :teams_lower_name_index)
    drop index(:teams, [:name], name: :teams_name_index)
  end

  def down do
    create unique_index(:teams, [:name], name: :teams_name_index)
    drop index(:teams, [], name: :teams_lower_name_index)
  end
end
