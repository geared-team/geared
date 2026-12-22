defmodule Geared.Repo.Migrations.CreateSessionHourHealth do
  use Ecto.Migration

  def change do
    create table(:session_hour_health, primary_key: false) do
      add :session_id, :text, null: false
      add :hour, :utc_datetime_usec, null: false
      add :agent, :text
      add :otel_at, :utc_datetime_usec
      add :hook_at, :utc_datetime_usec
      add :detail_calls, :boolean
      add :details_at, :utc_datetime_usec
      add :prompts, :boolean
      add :features_at, :utc_datetime_usec
      add :mode_at, :utc_datetime_usec
      add :config_at, :utc_datetime_usec
      add :toolset_at, :utc_datetime_usec
      add :version, :text
      add :skills_at, :utc_datetime_usec
    end

    create index(:session_hour_health, [:session_id, :hour])
    create index(:session_hour_health, [:hour])
  end
end
