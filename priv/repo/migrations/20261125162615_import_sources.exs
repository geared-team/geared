defmodule Geared.Repo.Migrations.ImportSources do
  use Ecto.Migration

  def change do
    alter table(:metric_points) do
      add :source_key, :string
    end

    create unique_index(:metric_points, [:source_key])

    create table(:imported_files, primary_key: false) do
      add :path, :text, primary_key: true
      add :size, :bigint, null: false
      add :mtime, :bigint, null: false
      timestamps(type: :utc_datetime_usec)
    end
  end
end
