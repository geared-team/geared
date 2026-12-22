defmodule Geared.Repo.Migrations.CreateSessionHourSources do
  use Ecto.Migration

  def change do
    create table(:session_hour_sources, primary_key: false) do
      add :session_id, :text, null: false
      add :hour, :utc_datetime_usec, null: false
      add :agent, :text
      add :source, :text, null: false
      add :events, :bigint, null: false
      add :last_at, :utc_datetime_usec, null: false
    end

    create index(:session_hour_sources, [:session_id, :hour])
    create index(:session_hour_sources, [:hour])
  end
end
