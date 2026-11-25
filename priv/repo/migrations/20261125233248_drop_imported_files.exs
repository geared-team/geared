defmodule Geared.Repo.Migrations.DropImportedFiles do
  use Ecto.Migration

  # Geared no longer reads local transcripts.
  def up, do: drop(table(:imported_files))

  def down do
    create table(:imported_files, primary_key: false) do
      add :path, :text, primary_key: true
      add :size, :bigint, null: false
      add :mtime, :bigint, null: false
      add :parser_version, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end
  end
end
