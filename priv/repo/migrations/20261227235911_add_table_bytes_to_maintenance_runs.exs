defmodule Geared.Repo.Migrations.AddTableBytesToMaintenanceRuns do
  use Ecto.Migration

  def change do
    alter table(:maintenance_runs) do
      add :table_bytes, :bigint
    end
  end
end
