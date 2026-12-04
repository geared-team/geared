defmodule Geared.Repo.Migrations.DropNameTimeIndexes do
  use Ecto.Migration

  # No query filters events or metric_points by `name`: the readers use
  # `kind`, `measure`, `time` and `session_id`, which have their own
  # indexes. The two indexes only made each insert slower and used disk.
  # They are dropped concurrently, so ingest does not wait.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute "DROP INDEX CONCURRENTLY IF EXISTS events_name_time_index"
    execute "DROP INDEX CONCURRENTLY IF EXISTS metric_points_name_time_index"
  end

  def down do
    execute "CREATE INDEX CONCURRENTLY IF NOT EXISTS events_name_time_index ON events (name, time)"

    execute "CREATE INDEX CONCURRENTLY IF NOT EXISTS metric_points_name_time_index ON metric_points (name, time)"
  end
end
