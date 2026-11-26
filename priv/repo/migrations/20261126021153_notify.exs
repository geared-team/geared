defmodule Geared.Repo.Migrations.Notify do
  use Ecto.Migration

  def change do
    # One row for each team, and one with team NULL for all teams.
    create table(:notify_settings) do
      add :team, :text
      add :budget_usd, :float
      add :slack_webhook, :text
      timestamps(type: :utc_datetime)
    end

    create unique_index(:notify_settings, [:team], nulls_distinct: false)

    # Each digest and budget alert that was sent. The unique index makes a
    # second send of the same message fail, also after a restart.
    create table(:notify_sent) do
      add :kind, :text, null: false
      add :team, :text
      add :period, :text, null: false
      add :threshold, :integer, null: false, default: 0
      add :sent_at, :utc_datetime, null: false
    end

    create unique_index(:notify_sent, [:kind, :team, :period, :threshold], nulls_distinct: false)
  end
end
