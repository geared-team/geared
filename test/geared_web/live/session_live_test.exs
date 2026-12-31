defmodule GearedWeb.SessionLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.Fixtures

  test "shows the events of a session in time order", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    {:ok, view, _html} = live(conn, ~p"/sessions/00000000-0000-4000-8000-000000000001")

    assert has_element?(view, "#timeline", "Model request")
    assert has_element?(view, "#timeline .text-destructive", "ShellError")
    assert has_element?(view, "#session-summary", "$0.01")

    # The anatomy of an OpenTelemetry capture has its tool calls and a table view.
    assert has_element?(view, "#anatomy-chart svg")
    assert has_element?(view, "#anatomy-chart-table td", "Bash")
  end

  test "shows each request speed only when the agent reported it", %{conn: conn} do
    events =
      for speed <- ["normal", "fast", "ultrafast", nil] do
        %{
          source: "otel",
          source_key: "speed-#{speed}",
          agent: "codex",
          name: "codex.sse_event",
          kind: "request",
          session_id: "speeds",
          time: DateTime.utc_now(),
          data: %{"model" => "gpt-6.2-sol", "speed" => speed, "input_tokens" => 100},
          attributes: %{}
        }
      end

    Geared.Activity.insert(Geared.Activity.Event, events)
    {:ok, view, _html} = live(conn, ~p"/sessions/speeds")

    assert has_element?(view, "#timeline [data-speed=fast]", "Fast")
    assert has_element?(view, "#timeline [data-speed=ultrafast]", "Ultrafast")
    assert has_element?(view, "#timeline [data-speed=normal]", "Standard")
    assert has_element?(view, "#timeline tr:not(:has([data-speed])) td", "gpt-6.2-sol")
  end

  test "gives the part of the session in the range when the range cuts it", %{conn: conn} do
    request = fn id, days_ago, cost ->
      %{
        "timeUnixNano" => "#{System.os_time(:nanosecond) - days_ago * 86_400_000_000_000}",
        "body" => %{"stringValue" => "claude_code.api_request"},
        "attributes" =>
          Enum.map(
            [
              {"session.id", "session-range-test"},
              {"request_id", id},
              {"model", "claude-opus-5-5"},
              {"cost_usd", "#{cost}"}
            ],
            fn {k, v} -> %{"key" => k, "value" => %{"stringValue" => v}} end
          )
      }
    end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                request.("session-range-old", 10, 4.0),
                request.("session-range-new", 2, 1.0)
              ]
            }
          ]
        }
      ]
    })

    {:ok, view, _html} = live(conn, ~p"/sessions/session-range-test?range=7d")
    assert has_element?(view, "#session-summary", "$5.00")
    assert has_element?(view, "#session-in-range", "cost $1.00")

    {:ok, view, _html} = live(conn, ~p"/sessions/session-range-test?range=30d")
    refute has_element?(view, "#session-in-range")

    # The trailing ranges end at the newest event, so a custom range misses
    # the session.
    from = Date.utc_today() |> Date.add(-20) |> Date.to_iso8601()
    to = Date.utc_today() |> Date.add(-15) |> Date.to_iso8601()
    {:ok, view, _html} = live(conn, ~p"/sessions/session-range-test?#{%{from: from, to: to}}")
    assert has_element?(view, "#session-in-range", "None of this session")
  end

  test "shows the skill runs of a session", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_skill_logs"))

    {:ok, view, _html} = live(conn, ~p"/sessions/00000000-0000-4000-8000-000000000103")

    assert has_element?(view, "#timeline", "Skill run")
    assert has_element?(view, "#timeline", "hello")
  end

  test "names the hook events in plain words and hides a configuration with no part", %{
    conn: conn
  } do
    hook = fn event, body ->
      Geared.Ingest.hook(
        Map.merge(%{"session_id" => "plain", "hook_event_name" => event}, body),
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{System.system_time(:millisecond) - 60_000}"
        }
      )
    end

    hook.("SessionStart", %{"geared_config" => %{"skills" => []}})
    hook.("UserPromptSubmit", %{"prompt_id" => "p1"})
    hook.("PostToolUse", %{"tool_name" => "Read", "tool_result_bytes" => 2048})

    {:ok, view, _html} = live(conn, ~p"/sessions/plain")

    assert has_element?(view, "#timeline", "Turn start")
    assert has_element?(view, "#timeline", "Tool result")
    refute has_element?(view, "#timeline", "turn_start")
    refute has_element?(view, "#timeline", "Configuration")

    {:ok, view, _html} = live(conn, ~p"/sessions/plain?only=failed")
    assert has_element?(view, "#only-count", "0 of 2 events")
  end

  test "pages through a long session and keeps the running cost" do
    conn = build_conn()
    session = Ecto.UUID.generate()
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    records =
      for i <- 1..501 do
        %{
          "timeUnixNano" => "#{1_795_611_950_000_000_000 + i * 1_000_000_000}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr.("session.id", session),
            attr.("cost_usd", "0.01"),
            attr.("request_id", "#{session}-#{i}")
          ]
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]
    })

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session}")
    assert has_element?(view, "#pages", "Page 1 of 2")

    {:ok, last, _html} = live(conn, ~p"/sessions/#{session}?page=99999999999999999999")
    assert has_element?(last, "#pages", "Page 2 of 2")
    {:ok, first, _html} = live(conn, ~p"/sessions/#{session}?page=abc")
    assert has_element?(first, "#pages", "Page 1 of 2")

    view |> element("#next-page") |> render_click()
    assert has_element?(view, "#pages", "Page 2 of 2")

    assert view
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#timeline tbody tr")
           |> Enum.count() == 1

    assert has_element?(view, "#timeline td", "5.010")
  end

  test "shows the person and the team and goes back to the person page", %{conn: conn} do
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr.("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr.("session.id", "owned"),
                    attr.("user.email", "ana@acme.dev"),
                    attr.("request_id", "r-owned"),
                    attr.("cost_usd", "0.5")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    {:ok, view, _html} = live(conn, ~p"/sessions/owned?range=30d")

    person = "/people/ana%40acme.dev?range=30d"
    assert has_element?(view, ~s(#session-person[href="#{person}"]), "ana@acme.dev")
    assert has_element?(view, ~s(#session-back[href="#{person}"]))
    refute has_element?(view, "#session-team")

    Geared.AccountsFixtures.team_fixture("platform")
    {:ok, view, _html} = live(conn, ~p"/sessions/owned?range=30d")
    assert has_element?(view, "#session-team", "platform")
  end

  test "goes back to the dashboard for an unknown session", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/sessions/unknown")
  end

  test "the failure drill opens the session with only its failed calls and approvals", %{
    conn: conn
  } do
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end
    start = System.os_time(:nanosecond) - 3_600_000_000_000

    record = fn i, body, attrs ->
      %{
        "timeUnixNano" => "#{start + i * 1_000_000_000}",
        "body" => %{"stringValue" => body},
        "attributes" => [
          attr.("session.id", "drill") | Enum.map(attrs, fn {k, v} -> attr.(k, v) end)
        ]
      }
    end

    records = [
      record.(1, "claude_code.api_request", [
        {"request_id", "session-drill-before"},
        {"cost_usd", "0.5"}
      ]),
      record.(2, "claude_code.tool_result", [{"tool_name", "Read"}, {"success", "true"}]),
      record.(3, "claude_code.tool_result", [
        {"tool_name", "WebFetch"},
        {"success", "false"},
        {"error_type", "FetchError"}
      ]),
      record.(4, "claude_code.tool_decision", [
        {"tool_name", "Bash"},
        {"decision", "accept"},
        {"source", "user_temporary"},
        {"tool_use_id", "b1"}
      ]),
      record.(4, "claude_code.tool_result", [
        {"tool_name", "Bash"},
        {"success", "true"},
        {"tool_use_id", "b1"},
        {"tool_parameters", JSON.encode!(%{"command" => "git status --short"})}
      ]),
      record.(5, "claude_code.tool_decision", [
        {"tool_name", "Edit"},
        {"decision", "accept"},
        {"source", "config"}
      ]),
      record.(6, "claude_code.api_request", [
        {"request_id", "session-drill-after"},
        {"cost_usd", "0.25"}
      ])
    ]

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]
    })

    # The sessions of a tool failure link to the session with the filter on.
    {:ok, list, _html} = live(conn, ~p"/sessions?tool_error=WebFetch")
    path = "/sessions/drill?only=failed&range=30d"
    assert has_element?(list, ~s(#session-drill a[href="#{path}"]))

    {:ok, view, _html} = live(conn, path)

    details =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#timeline tbody tr td:nth-child(3)")
      |> Enum.map(&LazyHTML.text/1)

    # The failed call and the approval by hand stay. The rule approval,
    # the good call and the requests do not.
    assert [failed, approval] = details
    assert failed =~ "WebFetch"
    # The approval names the command of its call, as the permissions page.
    assert approval =~ "Bash, `git status`"
    assert has_element?(view, "#only-count", "2 of 7 events")

    # The running cost still counts the requests before each row.
    assert has_element?(view, "#timeline td", "0.500")

    view |> element("#only-all") |> render_click()
    assert_patch(view, "/sessions/drill?range=30d")
    assert has_element?(view, "#timeline td", "0.750")
    refute has_element?(view, "#only-count")
  end

  test "a Codex subagent thread shows on the page of its main session, also under the filter",
       %{conn: conn} do
    at = DateTime.add(DateTime.utc_now(), -3600)
    nanos = "#{DateTime.to_unix(at, :nanosecond)}"
    a = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    log = fn session, attrs ->
      Geared.Ingest.ingest("logs", %{
        "resourceLogs" => [
          %{
            "resource" => %{"attributes" => []},
            "scopeLogs" => [
              %{
                "logRecords" => [
                  %{
                    "timeUnixNano" => nanos,
                    "body" => %{"stringValue" => "codex.tool_result"},
                    "attributes" => [a.("session.id", session) | attrs]
                  }
                ]
              }
            ]
          }
        ]
      })
    end

    log.("c-root", [a.("tool_name", "exec_command"), a.("success", "true")])
    log.("c-sub", [a.("tool_name", "get_issue"), a.("success", "false")])

    Geared.Ingest.hook(
      %{"session_id" => "c-root", "hook_event_name" => "SubagentStart", "agent_id" => "c-sub"},
      %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )

    {:ok, view, _html} = live(conn, ~p"/sessions/c-root?only=failed")
    assert has_element?(view, "#only-count", "1 of 3 events")
    assert has_element?(view, "#timeline", "get_issue")
  end

  test "the failed filter keeps terminal errors and hides compactions", %{conn: conn} do
    for event <- ~w(PreCompact PostCompact StopFailure) do
      Geared.Ingest.hook(
        %{
          "session_id" => "compact",
          "hook_event_name" => event,
          "trigger" => "auto",
          "error" => "rate_limit"
        },
        %{"x-geared-agent" => "claude_code"}
      )
    end

    {:ok, view, _} = live(conn, ~p"/sessions/compact")
    assert has_element?(view, "#timeline td", "Compaction start")
    assert has_element?(view, "#timeline td", "Compaction end")
    view |> element("#only-failed") |> render_click()
    assert has_element?(view, "#only-count", "1 of 3")
    assert has_element?(view, "#timeline td", "Failed (rate_limit)")
  end
end
