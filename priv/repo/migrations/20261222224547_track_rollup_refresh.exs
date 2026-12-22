defmodule Geared.Repo.Migrations.TrackRollupRefresh do
  use Ecto.Migration

  def change do
    # Wait for the current worker batch before requesting any table locks.
    execute "SELECT pg_advisory_xact_lock(4242001)", "SELECT pg_advisory_xact_lock(4242001)"
    execute "SET LOCAL lock_timeout = '5s'", "SET LOCAL lock_timeout = '5s'"

    alter table(:rollup_queue) do
      add :dirty_since, :utc_datetime_usec
    end

    alter table(:rollup_state) do
      add :refreshed_at, :utc_datetime_usec
      add :signals_ready, :boolean, null: false, default: true
    end

    execute "UPDATE rollup_state SET signals_ready = false WHERE EXISTS (SELECT FROM events) OR EXISTS (SELECT FROM metric_points)",
            "UPDATE rollup_state SET signals_ready = true"
  end
end
