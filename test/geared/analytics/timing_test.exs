defmodule Geared.Analytics.TimingTest do
  use Geared.DataCase, async: true

  alias Geared.{Analytics, Ingest}
  alias Geared.Analytics.Timing

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  defp log(name, session, at, attrs) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => name},
                  "attributes" => [
                    attr("session.id", session) | Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp prompt(session, at, attrs \\ []),
    do: log("claude_code.user_prompt", session, at, [prompt_length: 40] ++ attrs)

  defp request(session, at, id, attrs \\ []),
    do: log("claude_code.api_request", session, at, [request_id: id] ++ attrs)

  defp hook(session, event, at, extra \\ %{}) do
    Ingest.hook(
      Map.merge(%{"session_id" => session, "hook_event_name" => event}, extra),
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  # A prompt as a new client sends it: the OpenTelemetry event and the hook
  # with the same prompt ID.
  defp both(session, at, id, origin) do
    prompt(session, at, "prompt.id": id)

    hook(session, "UserPromptSubmit", at, %{
      "prompt_id" => id,
      "prompt_origin" => origin,
      "prompt_length" => 40
    })
  end

  defp keyboard(session, email, at, seconds) do
    Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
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

  setup do
    t0 = DateTime.add(DateTime.utc_now(), -7200) |> DateTime.truncate(:second)
    at = fn s -> DateTime.add(t0, s, :millisecond) end

    %{
      at: fn s -> at.(trunc(s * 1000)) end,
      filters: %{
        since: DateTime.add(t0, -60),
        until: DateTime.utc_now(),
        teams: :all,
        agent: nil,
        person: nil
      }
    }
  end

  defp human_seconds(filters), do: Analytics.overview(filters).total.human_hours * 3600

  test "parallel sessions of one person count once, and keyboard time is not human time", %{
    at: at,
    filters: f
  } do
    # Two sessions of ana overlap from 300 s to 600 s. Prompts without an
    # origin are human.
    prompt("p1", at.(0), "user.email": "ana@acme.dev")
    request("p1", at.(600), "r1", "user.email": "ana@acme.dev")
    prompt("p2", at.(300), "user.email": "ana@acme.dev")
    request("p2", at.(900), "r2", "user.email": "ana@acme.dev")
    keyboard("p1", "ana@acme.dev", at.(600), 5.0)

    # bo works at the same time, so the team adds his time.
    prompt("b1", at.(0), "user.email": "bo@acme.dev")
    request("b1", at.(100), "r3", "user.email": "bo@acme.dev")

    assert_in_delta human_seconds(f), 900 + 100, 0.01
    assert_in_delta human_seconds(%{f | person: "ana@acme.dev"}), 900, 0.01

    [team] = Analytics.overview(f).teams
    assert_in_delta team.human_hours * 3600, 1000, 0.01

    ana = f |> Analytics.supervision() |> Enum.find(&(&1.person == "ana@acme.dev"))
    assert_in_delta ana.human_hours * 3600, 900, 0.01
    assert_in_delta ana.keyboard_hours * 3600, 5, 0.01
    assert ana.max_peak == 2
  end

  test "a wait of more than 15 minutes is time away: it adds nothing and splits the span", %{
    at: at,
    filters: f
  } do
    prompt("s1", at.(0))
    request("s1", at.(60), "r1")
    # 1,000 s away.
    prompt("s1", at.(1060))
    request("s1", at.(1120), "r2")
    # 180 s to answer.
    prompt("s1", at.(1300))

    assert_in_delta human_seconds(f), 60 + 240, 0.01

    a = Analytics.attention(f)
    assert {a.prompts, a.waits, a.median_wait_seconds} == {3, 1, 180.0}
  end

  test "the prompts of a client that sends origins: only human ones start a turn", %{
    at: at,
    filters: f
  } do
    # The shape of a real capture: a human prompt starts two background
    # subagents, their hand-backs arrive as agent prompts, and two queued
    # OpenTelemetry prompts in the same millisecond have no hook prompt.
    both("s1", at.(0), "p1", "human")
    hook("s1", "Stop", at.(20), %{"background_tasks" => 2})
    both("s1", at.(20), "p2", "agent")
    hook("s1", "Stop", at.(22), %{"background_tasks" => 0})
    prompt("s1", at.(22.874), "prompt.id": "p3", prompt_length: 930)
    prompt("s1", at.(22.874), "prompt.id": "p4", prompt_length: 931)
    both("s1", at.(23), "p5", "agent")
    hook("s1", "Stop", at.(32), %{"background_tasks" => 0})
    both("s1", at.(100), "p6", "cross_session")
    hook("s1", "Stop", at.(110), %{"background_tasks" => 0})
    both("s1", at.(300), "p7", "human")

    a = Analytics.attention(f)
    assert {a.prompts, a.waits} == {2, 1}
    # The turn ends at the first Stop without background tasks.
    assert a.median_wait_seconds == 278.0
    assert_in_delta human_seconds(f), 300, 0.01
  end

  test "a Stop while background tasks run starts no wait", %{at: at, filters: f} do
    both("s1", at.(0), "p1", "human")
    hook("s1", "Stop", at.(30), %{"background_tasks" => 1})
    hook("s1", "Stop", at.(100), %{"background_tasks" => 0})
    both("s1", at.(200), "p2", "human")

    # The turn ends at 100 s, so the wait is 100 s.
    assert Analytics.attention(f).median_wait_seconds == 100.0
  end

  test "a later agent prompt does not hide time away after the first turn end", %{
    at: at,
    filters: f
  } do
    both("s1", at.(0), "p1", "human")
    hook("s1", "Stop", at.(10))
    both("s1", at.(1000), "p2", "task")
    hook("s1", "Stop", at.(1010))
    both("s1", at.(1100), "p3", "human")

    assert_in_delta human_seconds(f), 10, 0.01
    assert Analytics.attention(f).waits == 0
  end

  test "a session with hook prompts only, such as Cursor, takes its turns from the hook", %{
    at: at,
    filters: f
  } do
    hook("c1", "UserPromptSubmit", at.(0), %{"prompt_length" => 60})
    hook("c1", "Stop", at.(60))
    hook("c1", "UserPromptSubmit", at.(120), %{"prompt_length" => 8})

    a = Analytics.attention(f)
    assert {a.prompts, a.short_prompts, a.median_wait_seconds} == {2, 1, 60.0}
    assert_in_delta human_seconds(f), 120, 0.01
  end

  test "an old client sends each prompt twice, without an ID: it counts once", %{
    at: at,
    filters: f
  } do
    for s <- [0, 120] do
      log("codex.user_prompt", "x1", at.(s + 0.5), prompt_length: 40)
      hook("x1", "UserPromptSubmit", at.(s), %{"prompt_length" => 40})
    end

    hook("x1", "Stop", at.(60))

    a = Analytics.attention(f)
    assert {a.prompts, a.median_wait_seconds} == {2, 60.5}
  end

  test "signal rows do not move the end of a turn or the times of a session", %{
    at: at,
    filters: f
  } do
    # A turn without a Stop hook ends at the last event before the next
    # prompt. A mode change, a notification and the end of the session are
    # not agent work.
    prompt("g1", at.(0))
    request("g1", at.(60), "r1")

    log("claude_code.permission_mode_changed", "g1", at.(90),
      from_mode: "default",
      to_mode: "plan"
    )

    hook("g1", "Notification", at.(120), %{"notification_type" => "idle_prompt"})
    hook("g1", "SessionEnd", at.(3000))

    assert [%{ended_at: ended}] =
             Geared.Rollups.all("session_turns", f, "SELECT ended_at FROM rows")

    assert NaiveDateTime.compare(ended, DateTime.to_naive(at.(60))) == :eq

    assert [%{last: last, events: 2}] =
             Geared.Rollups.all(
               "session_hours",
               f,
               "SELECT max(last) AS last, sum(events) AS events FROM rows"
             )

    assert NaiveDateTime.compare(last, DateTime.to_naive(at.(60))) == :eq
    assert_in_delta human_seconds(f), 60, 0.01
  end

  test "an autonomous session has turns but no human prompts and no human time", %{
    at: at,
    filters: f
  } do
    prompt("a1", at.(0), query_source: "sdk")
    request("a1", at.(60), "r1", query_source: "sdk")

    assert [%{interactive: false}] =
             Geared.Rollups.all("session_turns", f, "SELECT interactive FROM rows")

    assert %{prompts: 0, waits: 0} = Timing.prompts(f)
    assert human_seconds(f) == 0
  end
end
