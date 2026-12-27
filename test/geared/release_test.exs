defmodule Geared.ReleaseTest do
  use Geared.DataCase, async: true, group: :rollup_lock

  import ExUnit.CaptureIO
  alias Geared.{Release, Retention}

  test "setup prints a link only before the first user exists" do
    assert capture_io(fn -> Release.server(:setup) end) =~ "/first-admin/"
    Geared.AccountsFixtures.user_fixture()
    refute capture_io(fn -> Release.server(:setup) end) =~ "/first-admin/"
  end

  test "upgrade check rejects a database with migrations missing from this release" do
    output = capture_io(fn -> Release.server(:upgrade_check) end)
    assert output =~ "applied_migrations: #{Repo.aggregate("schema_migrations", :count)}"
    Repo.query!("INSERT INTO schema_migrations (version) VALUES (99991231235959)")

    assert_raise RuntimeError, ~r/migrations that this release does not include/, fn ->
      Release.server(:upgrade_check)
    end
  end

  test "upgrade check rejects an outstanding migration" do
    Repo.query!(
      "DELETE FROM schema_migrations WHERE version = (SELECT max(version) FROM schema_migrations)"
    )

    assert_raise RuntimeError, ~r/database connection and migrations/, fn ->
      Release.server(:upgrade_check)
    end
  end

  test "preview keeps old rows and the run waits for the backfill" do
    {:ok, _} = Retention.save_setting(%{"raw_days" => "40"})

    Repo.query!(
      "INSERT INTO otlp_payloads (signal, body, inserted_at) VALUES ('logs', '{}', now() - interval '50 days')"
    )

    Repo.query!("UPDATE rollup_state SET backfill_before = now()")

    assert capture_io(fn -> Release.server(:retention_run) end) =~ "backfill_running"
    assert capture_io(fn -> Release.server(:rollups_backfill) end) =~ ":done"
    assert capture_io(fn -> Release.server(:retention_preview) end) =~ "raw_days: 40"
    assert Repo.exists?("otlp_payloads")
    capture_io(fn -> Release.server(:retention_run) end)
    refute Repo.exists?("otlp_payloads")
  end

  test "a second manual job cannot start while the first holds the lock" do
    lock = {Retention, make_ref()}
    assert :global.set_lock(lock, [node()], 0)

    try do
      assert_raise RuntimeError, ~r/job is busy/, fn -> Release.server(:retention_run) end
    after
      :global.del_lock(lock, [node()])
    end
  end
end
