defmodule Geared.Repo.Migrations.RecordMaintenanceAndStorage do
  use Ecto.Migration

  def change do
    create table(:maintenance_runs) do
      add :job, :string, null: false
      add :outcome, :string, null: false
      add :duration_ms, :bigint, null: false
      add :finished_at, :utc_datetime_usec, null: false
      add :free_bytes, :bigint
      add :total_bytes, :bigint
    end

    create index(:maintenance_runs, [:finished_at])
  end
end
