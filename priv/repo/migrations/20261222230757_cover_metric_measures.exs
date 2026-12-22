defmodule Geared.Repo.Migrations.CoverMetricMeasures do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:metric_points, [:temporality, :time],
             include: [:measure, :value, :agent],
             where: "measure IS NOT NULL",
             concurrently: true
           )
  end
end
