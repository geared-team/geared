defmodule Geared.Analytics.ActivityCalendarTest do
  # The time zone is application config, so these tests do not run at the
  # same time as others.
  use Geared.DataCase, async: false

  alias Geared.Ingest
  alias Geared.Analytics.{ActivityCalendar, Timing}

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}

  defp log(name, session, at, attrs) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => name},
                  "attributes" => [
                    attr("session.id", session),
                    attr("user.email", "ana@acme.com")
                    | Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp prompt(session, at), do: log("claude_code.user_prompt", session, at, prompt_length: 40)

  defp request(session, at),
    do: log("claude_code.api_request", session, at, request_id: "#{session}-#{at}")

  setup do
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")
    on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)
  end

  test "cells are local weekdays and hours, and the human cells are the waits before prompts" do
    # Monday 02:50 UTC is Sunday 23:50 in Sao Paulo (UTC-3). The turn ends
    # at 02:55 and the next prompt answers it at 03:05.
    t0 = ~U[2026-11-23 02:50:00Z]
    prompt("night", t0)
    request("night", DateTime.add(t0, 300))
    prompt("night", DateTime.add(t0, 900))
    request("night", DateTime.add(t0, 1200))

    # Monday 15:00 UTC is Monday 12:00 in Sao Paulo. A wait from 15:10 to 15:20.
    t1 = ~U[2026-11-23 15:00:00Z]
    prompt("day", t1)
    request("day", DateTime.add(t1, 600))
    prompt("day", DateTime.add(t1, 1200))
    request("day", DateTime.add(t1, 1800))

    filters = %{
      since: ~U[2026-11-22 00:00:00Z],
      until: ~U[2026-11-24 00:00:00Z],
      teams: :all,
      agent: nil,
      person: nil
    }

    c = ActivityCalendar.calendar(filters)

    # Agent time: first to last row in each UTC hour, 02:50 to 02:55 and
    # 03:05 to 03:10, then 15:00 to 15:30.
    assert c.agent == %{{7, 23} => 300.0, {1, 0} => 300.0, {1, 12} => 1800.0}

    # Human reply time: the waits, cut at the local midnight. The time while
    # the agent runs is not in it.
    assert c.human == %{{7, 23} => 300.0, {1, 0} => 300.0, {1, 12} => 600.0}
    total = c.human |> Map.values() |> Enum.sum()
    assert_in_delta total, Timing.prompts(filters).wait_seconds, 1.0e-6

    # Sunday and the hour after midnight are overnight and weekend time.
    assert_in_delta ActivityCalendar.off_hours_share(c.agent), 600 / 2400, 1.0e-9
  end

  test "overnight and weekend cells" do
    assert ActivityCalendar.off_hours?({6, 12})
    assert ActivityCalendar.off_hours?({1, 7})
    assert ActivityCalendar.off_hours?({5, 20})
    refute ActivityCalendar.off_hours?({1, 8})
    refute ActivityCalendar.off_hours?({5, 19})
    assert ActivityCalendar.off_hours_share(%{}) == nil
  end
end
