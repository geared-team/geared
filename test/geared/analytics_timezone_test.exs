defmodule Geared.AnalyticsTimezoneTest do
  # Changes the global time zone setting, so it cannot run with other tests.
  use Geared.DataCase, async: false

  import Geared.Fixtures
  alias Geared.{Analytics, Ingest}

  setup do
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")
    on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)
    Ingest.ingest("logs", otlp("claude_logs"))
    :ok
  end

  test "puts each row in the local bucket that the bucket list contains" do
    # The fixture events are at 2026-11-25 13:05 UTC, which is 10:05 in São Paulo.
    filters = %{
      since: ~U[2026-11-25 12:00:00Z],
      until: ~U[2026-11-25 15:00:00Z],
      teams: :all,
      agent: nil
    }

    %{buckets: buckets, rows: [row]} = Analytics.series(filters, "hour")

    assert NaiveDateTime.truncate(row.bucket, :second) == ~N[2026-11-25 10:00:00]
    assert row.bucket in buckets
  end

  test "gives the session start in the local time zone" do
    summary = Analytics.session("00000000-0000-4000-8000-000000000001", %{teams: :all})

    assert NaiveDateTime.truncate(summary.started_local, :second).hour == 10
  end
end
