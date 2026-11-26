defmodule Geared.Repo.Migrations.CreateSampleData do
  use Ecto.Migration

  # One row while the sample data is loaded: the keys of its rows, so
  # Geared.SampleData.remove/0 deletes them and nothing else.
  def change do
    create table(:sample_data) do
      add :session_ids, {:array, :text}, null: false
      add :row_ids, :map, null: false
      add :seats, :map, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end
  end
end
