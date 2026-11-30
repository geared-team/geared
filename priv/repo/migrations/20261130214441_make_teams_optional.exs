defmodule Geared.Repo.Migrations.MakeTeamsOptional do
  use Ecto.Migration

  # Both changes only change the catalog, so they hold their lock for a
  # moment and rewrite no rows.
  #
  # - A token can have no team. The data of such a token keeps the
  #   team.name that the agent sends.
  # - `admin_made` marks a team that an admin made on the admin page. The
  #   old setup page made a team for each token, and such a team must not
  #   turn the team views on (`Geared.Accounts.teams?/0`). Existing teams
  #   stay false.
  def up do
    execute "ALTER TABLE ingest_tokens ALTER COLUMN team_id DROP NOT NULL"

    alter table(:teams) do
      add :admin_made, :boolean, null: false, default: false
    end
  end

  def down do
    alter table(:teams) do
      remove :admin_made
    end

    execute "ALTER TABLE ingest_tokens ALTER COLUMN team_id SET NOT NULL"
  end
end
