defmodule Geared.Repo.Migrations.AddVersionToRollupState do
  use Ecto.Migration

  # The version of the rollup definitions that built the stored rows
  # (`Geared.Rollups.upgrade/0`). The stored rows come from version 1, so
  # this deploy does not start a new build. A change of the definitions
  # increases `Geared.Rollups.version/0` and needs no migration.
  #
  # The rollup job reads `rollup_state` in a transaction that can last
  # minutes during a backfill. The column add waits at most 5 s for its
  # lock, so pages and the job do not stop behind it.
  def up do
    execute "SET LOCAL lock_timeout = '5s'"

    alter table(:rollup_state) do
      add :version, :integer, null: false, default: 1
    end
  end

  def down do
    alter table(:rollup_state) do
      remove :version
    end
  end
end
