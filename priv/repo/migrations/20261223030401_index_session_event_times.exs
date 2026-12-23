defmodule Geared.Repo.Migrations.IndexSessionEventTimes do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:events, [:session_id, :time], concurrently: true)
  end
end
