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

  test "weekly charts end at local midnight and keep the shorter week across daylight saving time" do
    Application.put_env(:geared, :timezone, "America/New_York")
    filters = %{since: ~U[2026-02-28 20:00:00Z], until: ~U[2026-03-09 04:00:00Z]}

    assert [week, partial] = Analytics.Calendar.recent_weeks(filters, 9)
    assert week.full
    assert {week.from, week.to} == {~D[2026-03-02], ~D[2026-03-08]}
    assert DateTime.diff(week.until, week.since, :hour) == 167
    refute partial.full
    assert partial.since == filters.since
    assert DateTime.compare(partial.until, week.since) == :eq
  end

  test "a stop counts the weekdays of the local time zone" do
    # From Sunday 20:00 to Tuesday 22:30 in Sao Paulo is 46.5 hours of
    # weekdays. In UTC, Monday starts 3 hours earlier, so it is 49.5 hours.
    refute Analytics.stopped?(~U[2026-11-22 23:00:00Z], ~U[2026-11-25 01:30:00Z])
    assert Analytics.stopped?(~U[2026-11-22 23:00:00Z], ~U[2026-11-25 05:00:00Z])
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

  test "after hours are in the local time zone" do
    # 10:30 UTC on a Wednesday is 07:30 in São Paulo, before working hours.
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(~U[2026-11-25 10:30:00Z], :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => [
                    %{"key" => "session.id", "value" => %{"stringValue" => "early"}},
                    %{"key" => "user.email", "value" => %{"stringValue" => "ana@acme.com"}}
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    filters = %{
      since: ~U[2026-11-25 00:00:00Z],
      until: ~U[2026-11-26 00:00:00Z],
      teams: :all,
      agent: nil,
      person: "ana@acme.com"
    }

    assert [%{sessions: 1, after_hours: 1}] = Analytics.supervision(filters)
  end
end
