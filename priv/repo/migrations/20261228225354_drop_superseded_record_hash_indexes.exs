defmodule Geared.Repo.Migrations.DropSupersededRecordHashIndexes do
  use Ecto.Migration

  # Release the writer locks from the unique index build before removing old indexes.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    for table <- [:events, :metric_points] do
      drop_if_exists index(table, [:record_hash], concurrently: true)

      # PostgreSQL uses a different name for indexes copied with LIKE in Cloud.
      drop_if_exists index(table, [:record_hash],
                       name: "#{table}_record_hash_idx",
                       concurrently: true
                     )
    end
  end

  def down do
    for table <- [:events, :metric_points] do
      create_if_not_exists index(table, [:record_hash],
                             where: "record_hash IS NOT NULL",
                             concurrently: true
                           )
    end
  end
end
