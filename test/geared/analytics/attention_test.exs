defmodule Geared.Analytics.AttentionTest do
  use Geared.DataCase, async: true

  alias Geared.{Analytics, Ingest, Rollups}
  alias Geared.Analytics.Attention

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  defp log(name, session, at, attrs) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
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

  defp hook(session, event, at, extra \\ %{}) do
    Ingest.hook(
      Map.merge(%{"session_id" => session, "hook_event_name" => event}, extra),
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  setup do
    t0 = DateTime.add(DateTime.utc_now(), -7200) |> DateTime.truncate(:second)

    %{
      t0: t0,
      filters: %{since: DateTime.add(t0, -60), until: DateTime.utc_now(), teams: :all, agent: nil}
    }
  end

  test "counts short prompts, approvals by hand and the wait after each turn", %{
    t0: t0,
    filters: f
  } do
    log("claude_code.user_prompt", "s1", t0, prompt_length: 120)
    # The turn ends 1 minute later, and the person answers 4 minutes after that.
    hook("s1", "Stop", DateTime.add(t0, 60))
    log("claude_code.user_prompt", "s1", DateTime.add(t0, 300), prompt_length: 8)
    # A reply after an hour is time away, not a wait.
    hook("s1", "Stop", DateTime.add(t0, 400))
    log("claude_code.user_prompt", "s1", DateTime.add(t0, 4000), prompt_length: 30)

    log("claude_code.tool_decision", "s1", t0,
      tool_name: "Bash",
      decision: "accept",
      source: "user_temporary",
      tool_use_id: "t1"
    )

    log("claude_code.tool_decision", "s1", t0,
      tool_name: "Bash",
      decision: "accept",
      source: "config",
      tool_use_id: "t2"
    )

    # A claude -p run is autonomous: its prompts are not human attention.
    log("claude_code.api_request", "auto", t0, request_id: "r1", query_source: "sdk")
    log("claude_code.user_prompt", "auto", DateTime.add(t0, 10), prompt_length: 5)
    log("claude_code.user_prompt", "auto", DateTime.add(t0, 20), prompt_length: 50)

    a = Analytics.attention(f)

    assert {a.prompts, a.short_prompts} == {3, 1}
    assert a.approvals == 1
    assert a.waits == 1
    assert_in_delta a.wait_hours, 240 / 3600, 0.001
  end

  test "gives each session one work type from its tools and commits", %{t0: t0, filters: f} do
    tool = fn session, name, i ->
      log("claude_code.tool_result", session, t0,
        tool_name: name,
        success: true,
        tool_use_id: "#{session}-#{i}"
      )
    end

    tool.("code", "Edit", 1)
    tool.("research", "WebFetch", 1)
    tool.("research", "Read", 2)
    tool.("ops", "Bash", 1)
    tool.("reading", "Read", 1)

    types =
      Rollups.all(
        "session_hours",
        f,
        "SELECT root, #{Attention.work_type_sql()} AS type FROM rows GROUP BY root"
      )
      |> Map.new(&{&1.root, &1.type})

    assert types == %{
             "code" => "code",
             "research" => "research",
             "ops" => "operations",
             "reading" => "reading"
           }
  end

  test "groups sessions by configuration and shows numbers for any count of sessions", %{
    t0: t0,
    filters: f
  } do
    for i <- 1..5,
        do:
          hook("a#{i}", "SessionStart", t0, %{
            "geared_config" => %{"CLAUDE.md" => "aaaaaaaaaaaaaaaa"}
          })

    hook("b1", "SessionStart", t0, %{"geared_config" => %{"CLAUDE.md" => "bbbbbbbbbbbbbbbb"}})
    log("claude_code.api_request", "b1", t0, request_id: "r-b1", cost_usd: "2.0")

    groups = Analytics.configs(f) |> Enum.sort_by(& &1.sessions)

    # A configuration with one session still shows its spend.
    assert [%{sessions: 1, spend_per_session: 2.0}, %{sessions: 5}] = groups
  end
end
