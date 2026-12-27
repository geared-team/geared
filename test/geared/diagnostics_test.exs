defmodule Geared.DiagnosticsTest do
  use Geared.DataCase, async: true, group: :rollup_lock

  import ExUnit.CaptureIO
  alias Geared.{Diagnostics, Operations, Release}

  test "doctor reports a missing migration instead of failing before it prints JSON" do
    assert %{"ready" => true, "devices" => %{"total" => 0}} =
             capture_io(fn -> Release.server(:doctor_json) end) |> JSON.decode!()

    Repo.query!(
      "DELETE FROM schema_migrations WHERE version = (SELECT max(version) FROM schema_migrations)"
    )

    for task <- [:doctor_json, :support_bundle] do
      assert capture_io(fn -> Release.server(task) end) |> JSON.decode!() == %{"ready" => false}
    end
  end

  test "the support bundle excludes free text and nested fields from status" do
    private = "private@example.invalid"
    status = Operations.status()

    report =
      Diagnostics.support(%{
        status
        | available_version: private,
          disk: %{free_bytes: 123, path: private},
          database_security: :unknown,
          scheduled_sync: {DateTime.utc_now(), private},
          github: private,
          vm: %{status.vm | memory_bytes: private}
      })

    assert report.disk_free_bytes == 123
    refute Map.has_key?(report, :database_tls)
    refute JSON.encode!(report) =~ private

    bundle = capture_io(fn -> Release.server(:support_bundle) end) |> JSON.decode!()
    assert bundle["ready"]
    assert Map.keys(bundle) -- ~w(ready app_version database_bytes database_tls database_superuser
      disk_free_bytes backup_present rollups_pending queued_sessions queued_changes smtp_configured
      github_configured uptime_seconds memory_bytes) == []
  end

  test "maintenance shows a completed manual backfill" do
    Repo.query!("UPDATE rollup_state SET backfill_before = now()")
    capture_io(fn -> Release.server(:rollups_backfill) end)
    assert [%{job: "backfill", outcome: "ok"} | _] = Diagnostics.maintenance().recent
  end
end
