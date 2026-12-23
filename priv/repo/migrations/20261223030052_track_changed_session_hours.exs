defmodule Geared.Repo.Migrations.TrackChangedSessionHours do
  use Ecto.Migration

  def up do
    # Both queues use one sequence so a busy session cannot starve a full refresh.
    create table(:rollup_changes, primary_key: false) do
      add :id, :bigint, primary_key: true, default: fragment("nextval('rollup_queue_id_seq')")
      add :session_id, :text, null: false
      add :hour, :utc_datetime_usec, null: false
      add :kinds, {:array, :text}, null: false
    end

    create index(:rollup_changes, [:session_id, :id])
  end

  def down do
    execute "SELECT pg_advisory_xact_lock(4242001)"
    execute "LOCK TABLE rollup_changes IN ACCESS EXCLUSIVE MODE"
    execute "INSERT INTO rollup_queue (session_id) SELECT DISTINCT session_id FROM rollup_changes"
    drop table(:rollup_changes)
  end
end
