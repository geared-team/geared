defmodule Geared.Repo.Migrations.CreatePracticeHelpers do
  use Ecto.Migration

  # The practices that a person offers help with, from their own person
  # page. One row for each person and practice.
  def change do
    create table(:practice_helpers) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :practice, :text, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:practice_helpers, [:user_id, :practice])
  end
end
