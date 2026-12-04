defmodule Geared.Repo.Migrations.AddRecordHash do
  use Ecto.Migration

  # The hash of each OpenTelemetry record (`Geared.Ingest.put_hashes/1`), so
  # a payload that arrives twice adds its rows once. Old rows have no hash.
  # The old release writes rows without a hash while this migration runs,
  # so the column is nullable.
  #
  # The column add waits at most 5 s for its table lock. A longer wait would
  # stop every insert and read of the table behind it. The indexes are built
  # concurrently, so ingest does not wait. A failed concurrent build leaves
  # an invalid index, which the next run drops and builds again.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    repo().query!("SET lock_timeout = '5s'")

    for table <- ~w(events metric_points) do
      index = "#{table}_record_hash_index"
      repo().query!("ALTER TABLE #{table} ADD COLUMN IF NOT EXISTS record_hash bigint")

      %{rows: invalid} =
        repo().query!(
          "SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid WHERE c.relname = $1 AND NOT i.indisvalid",
          [index]
        )

      if invalid != [], do: repo().query!("DROP INDEX CONCURRENTLY #{index}")

      repo().query!(
        "CREATE INDEX CONCURRENTLY IF NOT EXISTS #{index} ON #{table} (record_hash) WHERE record_hash IS NOT NULL",
        [],
        timeout: :infinity
      )
    end
  end

  def down do
    for table <- ~w(events metric_points) do
      repo().query!("DROP INDEX CONCURRENTLY IF EXISTS #{table}_record_hash_index")
      repo().query!("ALTER TABLE #{table} DROP COLUMN IF EXISTS record_hash")
    end
  end
end
