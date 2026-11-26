defmodule Geared.Repo.Migrations.CreateAnnotations do
  use Ecto.Migration

  def change do
    # A change that a person marks on the timeline. `team` NULL is all teams.
    create table(:annotations) do
      add :at, :utc_datetime, null: false
      add :title, :text, null: false
      add :note, :text
      add :team, :text
      add :repo, :text
      add :user_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create index(:annotations, [:at])
  end
end
