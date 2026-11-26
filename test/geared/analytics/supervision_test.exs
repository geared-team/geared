defmodule Geared.Analytics.SupervisionTest do
  use Geared.DataCase, async: true

  alias Geared.Ingest
  alias Geared.Analytics.Supervision

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  defp log(name, session, email, team, at, attrs) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => name},
                  "attributes" =>
                    [attr("session.id", session), attr("user.email", email)] ++
                      Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp human(session, email, team, at, seconds) do
    Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => "claude_code.active_time.total",
                  "sum" => %{
                    "aggregationTemporality" => 1,
                    "dataPoints" => [
                      %{
                        "timeUnixNano" => nanos(at),
                        "asDouble" => seconds,
                        "attributes" => [
                          attr("session.id", session),
                          attr("user.email", email),
                          attr("type", "user")
                        ]
                      }
                    ]
                  }
                }
              ]
            }
          ]
        }
      ]
    })
  end

  describe "the rules" do
    # Each turn is a session of its own: a prompt at `from` and a request at
    # `to`, in the same hour so the window edges do not matter.
    defp turn(session, email, from, to) do
      log("claude_code.user_prompt", session, email, "platform", from, prompt_length: 40)

      log("claude_code.api_request", session, email, "platform", to,
        request_id: "rules-#{session}"
      )
    end

    test "days, parallel sessions and working hours" do
      # 2026-11-18 is a Wednesday, 2026-11-21 a Saturday.
      at = fn naive -> DateTime.from_naive!(naive, "Etc/UTC") end

      # A turn is cut at local midnight.
      turn("m1", "cut@acme.com", at.(~N[2026-11-18 23:50:00]), at.(~N[2026-11-19 00:20:00]))
      turn("m2", "edge@acme.com", at.(~N[2026-11-18 22:00:00]), at.(~N[2026-11-19 00:00:00]))

      # Turns must overlap for a minute, and turns that only touch do not
      # overlap. Three turns can overlap.
      turn("o1", "short@acme.com", at.(~N[2026-11-18 09:00:00]), at.(~N[2026-11-18 10:00:00]))
      turn("o2", "short@acme.com", at.(~N[2026-11-18 09:59:30]), at.(~N[2026-11-18 10:30:00]))
      turn("o3", "minute@acme.com", at.(~N[2026-11-18 09:00:00]), at.(~N[2026-11-18 10:00:00]))
      turn("o4", "minute@acme.com", at.(~N[2026-11-18 09:59:00]), at.(~N[2026-11-18 10:30:00]))
      turn("t1", "touch@acme.com", at.(~N[2026-11-18 09:00:00]), at.(~N[2026-11-18 10:00:00]))
      turn("t2", "touch@acme.com", at.(~N[2026-11-18 10:00:00]), at.(~N[2026-11-18 11:00:00]))
      turn("t3", "three@acme.com", at.(~N[2026-11-18 09:00:00]), at.(~N[2026-11-18 10:00:00]))
      turn("t4", "three@acme.com", at.(~N[2026-11-18 09:30:00]), at.(~N[2026-11-18 11:00:00]))
      turn("t5", "three@acme.com", at.(~N[2026-11-18 09:45:00]), at.(~N[2026-11-18 09:50:00]))
      turn("z1", "zero@acme.com", at.(~N[2026-11-18 09:00:00]), at.(~N[2026-11-18 09:00:00]))

      # Working hours are 8:00 to 19:00 from Monday to Friday.
      for {naive, i} <-
            Enum.with_index([
              ~N[2026-11-18 07:59:59],
              ~N[2026-11-18 08:00:00],
              ~N[2026-11-18 18:59:59],
              ~N[2026-11-18 19:00:00],
              ~N[2026-11-21 12:00:00]
            ]),
          do: turn("w#{i}", "hours@acme.com", at.(naive), at.(naive))

      filters = %{
        since: ~U[2026-11-18 00:00:00Z],
        until: ~U[2026-11-22 00:00:00Z],
        teams: :all,
        agent: nil,
        person: nil
      }

      rows = filters |> Supervision.load() |> Map.new(&{&1.person, &1})

      assert %{days: 2, max_peak: 1} = rows["cut@acme.com"]
      assert_in_delta rows["cut@acme.com"].agent_hours, 0.5, 0.001
      assert %{days: 1} = rows["edge@acme.com"]
      assert %{max_peak: 1} = rows["short@acme.com"]
      assert %{max_peak: 2} = rows["minute@acme.com"]
      assert %{max_peak: 1} = rows["touch@acme.com"]
      assert %{max_peak: 3} = rows["three@acme.com"]
      assert %{days: 1, max_peak: 1} = rows["zero@acme.com"]
      assert %{after_hours: 3, sessions: 5} = rows["hours@acme.com"]
    end

    test "a long day is more than 10 hours" do
      refute Supervision.long_day?(10 * 3600)
      assert Supervision.long_day?(10 * 3600 + 1)
    end
  end

  test "the weekly trend ends at local midnight, so no day is cut in two" do
    today = Date.utc_today()
    day = DateTime.new!(Date.add(today, -9), ~T[00:00:00])

    log("claude_code.user_prompt", "w", "ana@acme.com", "platform", DateTime.add(day, 9 * 3600),
      prompt_length: 40
    )

    for {h, r} <- [{9, "w1"}, {15, "w2"}] do
      log("claude_code.api_request", "w", "ana@acme.com", "platform", DateTime.add(day, h * 3600),
        request_id: r
      )
    end

    filters = %{
      since: day,
      until: DateTime.add(day, 7 * 86_400 + 14 * 3600),
      teams: :all,
      agent: nil,
      person: nil
    }

    trend = Supervision.trend(filters, 2)

    assert [{first_last_day, %{days: 1, sessions: 1}}, {last_day, nil}] = trend
    assert first_last_day == DateTime.to_date(day)
    assert last_day == Date.add(DateTime.to_date(day), 7)
  end

  test "the internal thread of the Codex terminal UI is not a parallel session" do
    # The real capture has the session and an internal thread with its own ID.
    Ingest.ingest("logs", Geared.Fixtures.otlp("codex_tui_logs"))

    filters = %{
      since: ~U[2026-11-26 00:00:00Z],
      until: ~U[2026-11-27 00:00:00Z],
      teams: :all,
      agent: nil,
      person: nil
    }

    assert [%{sessions: 2, max_peak: 1}] = Supervision.load(filters)
  end

  test "a Codex subagent thread is part of its root session, not a parallel session" do
    t0 = DateTime.add(DateTime.utc_now(), -3 * 3600) |> DateTime.truncate(:second)
    at = fn m -> DateTime.add(t0, m * 60) end

    log("codex.user_prompt", "root", "ana@acme.com", "platform", at.(0), prompt_length: 50)
    log("codex.tool_result", "root", "ana@acme.com", "platform", at.(30), agent_name: "/root")

    # The thread sends OpenTelemetry with its own ID, at the same time.
    for m <- [5, 25] do
      log("codex.tool_result", "thread-2", "ana@acme.com", "platform", at.(m),
        agent_name: "/root/worker"
      )
    end

    # Its hooks send the root session, with the thread as agent_id.
    Ingest.hook(
      %{
        "session_id" => "root",
        "hook_event_name" => "SubagentStop",
        "agent_id" => "thread-2",
        "agent_type" => "default"
      },
      %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(at.(25))}"}
    )

    filters = %{
      since: DateTime.add(t0, -60),
      until: DateTime.utc_now(),
      teams: :all,
      agent: nil,
      person: nil
    }

    assert [%{sessions: 1, max_peak: 1}] = Supervision.load(filters)
    assert %{sessions: 1} = Geared.Analytics.headline(filters)
    assert %{people: [%{sessions: 1}]} = Geared.Analytics.people(filters)
  end

  describe "load/1" do
    setup do
      # A Wednesday 7 to 13 days ago, at midnight UTC (the test time zone).
      today = Date.utc_today()
      wednesday = Date.add(today, -7 - Integer.mod(Date.day_of_week(today) - 3, 7))
      day = DateTime.new!(wednesday, ~T[00:00:00])
      at = fn h, m -> DateTime.add(day, h * 3600 + m * 60) end
      saturday = DateTime.add(day, 3 * 86_400 + 10 * 3600)

      # s1: a turn from 09:00 to 09:20, and a prompt again at 21:00. The day
      # has 12 hours from the first to the last activity, but not 10 agent
      # hours, so it is not long.
      log("claude_code.user_prompt", "s1", "ana@acme.com", "platform", at.(9, 0),
        prompt_length: 60
      )

      log("claude_code.api_request", "s1", "ana@acme.com", "platform", at.(9, 20),
        request_id: "r1"
      )

      log("claude_code.tool_decision", "s1", "ana@acme.com", "platform", at.(9, 10),
        tool_name: "Bash",
        decision: "accept",
        source: "user_temporary",
        tool_use_id: "t1"
      )

      log("claude_code.user_prompt", "s1", "ana@acme.com", "platform", at.(21, 0),
        prompt_length: 40
      )

      log("claude_code.api_request", "s1", "ana@acme.com", "platform", at.(21, 0),
        request_id: "r2"
      )

      human("s1", "ana@acme.com", "platform", at.(9, 20), 600.0)

      # s2: 09:05 to 09:15, with a wait of 2 minutes after the first turn.
      log("codex.user_prompt", "s2", "ana@acme.com", "platform", at.(9, 5), prompt_length: 8)

      Ingest.hook(%{"session_id" => "s2", "hook_event_name" => "Stop"}, %{
        "x-geared-agent" => "codex",
        "x-geared-time" => "#{DateTime.to_unix(at.(9, 6))}"
      })

      log("codex.user_prompt", "s2", "ana@acme.com", "platform", at.(9, 8), prompt_length: 50)
      log("codex.tool_result", "s2", "ana@acme.com", "platform", at.(9, 15), tool_name: "exec")

      # s3: 09:12 to 09:14, the third session at the same time.
      log("claude_code.user_prompt", "s3", "ana@acme.com", "platform", at.(9, 12),
        prompt_length: 40
      )

      log("claude_code.api_request", "s3", "ana@acme.com", "platform", at.(9, 14),
        request_id: "r3"
      )

      # s4: a claude -p run at the same time is autonomous and not counted.
      for {m, r} <- [{0, "r4"}, {30, "r5"}] do
        log("claude_code.api_request", "s4", "ana@acme.com", "platform", at.(9, m),
          request_id: r,
          query_source: "sdk"
        )
      end

      # The prompt of the autonomous session is not a short prompt of ana.
      log("claude_code.user_prompt", "s4", "ana@acme.com", "platform", at.(9, 1),
        prompt_length: 5
      )

      # s5: starts at 20:00, after hours.
      log("claude_code.user_prompt", "s5", "ana@acme.com", "platform", at.(20, 0),
        prompt_length: 40
      )

      log("claude_code.api_request", "s5", "ana@acme.com", "platform", at.(20, 5),
        request_id: "r6"
      )

      # bo works on a Saturday.
      log("claude_code.user_prompt", "s6", "bo@acme.com", "data", saturday, prompt_length: 40)

      %{
        filters: %{
          since: day,
          until: DateTime.add(day, 7 * 86_400),
          teams: :all,
          agent: nil,
          person: nil
        }
      }
    end

    test "measures the supervision load of each person", %{filters: f} do
      assert [ana, bo] = Supervision.load(f)

      assert %{
               person: "ana@acme.com",
               team: "platform",
               sessions: 4,
               autonomous: 1,
               median_peak: 3,
               max_peak: 3,
               short_prompts: 1,
               approvals: 1,
               after_hours: 1,
               long_days: 0,
               days: 1
             } = ana

      assert_in_delta ana.agent_hours, 25 / 60, 0.001
      # The turns and the wait of s2 and s3 are inside the turn of s1, so the
      # human time is the union, not the sum. The measured 600 s of keyboard
      # time is a detail.
      assert_in_delta ana.human_hours, 25 / 60, 0.001
      assert_in_delta ana.keyboard_hours, 600 / 3600, 0.001
      assert_in_delta ana.wait_hours, 120 / 3600, 0.001
      assert_in_delta ana.short_per_hour, 1 / (25 / 60), 0.001

      assert %{person: "bo@acme.com", sessions: 1, after_hours: 1, short_per_hour: nil} = bo
    end

    test "rolls the people up to teams, and follows the person filter", %{filters: f} do
      assert [%{team: "data", people: 1}, %{team: "platform", people: 1, max_peak: 3}] =
               f |> Supervision.load() |> Supervision.teams(nil)

      assert [%{person: "bo@acme.com"}] = Supervision.load(%{f | person: "bo@acme.com"})
    end
  end
end
