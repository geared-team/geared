defmodule Geared.Repo.Migrations.CreateSessionSkills do
  use Ecto.Migration

  # The installed skills of each session start, from the Geared client
  # (`Geared.Ingest.hook/3`). One row for each session and skill list. The
  # skills page reads this narrow table instead of the session_config rows,
  # which are far apart in the large events table (docs/rollups.md).
  def change do
    create table(:session_skills) do
      add :session_id, :text, null: false
      add :time, :utc_datetime_usec, null: false
      add :list, :text, null: false
      add :skills, :map, null: false
    end

    create unique_index(:session_skills, [:session_id, :list])
    create index(:session_skills, [:time])
  end
end
