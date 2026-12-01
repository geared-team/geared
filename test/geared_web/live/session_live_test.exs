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
  end

  test "pages through a long session and keeps the running cost" do
    conn = build_conn()
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    records =
      for i <- 1..501 do
        %{
          "timeUnixNano" => "#{1_795_611_950_000_000_000 + i * 1_000_000_000}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr.("session.id", "long"),
            attr.("cost_usd", "0.01"),
            attr.("request_id", "r#{i}")
          ]
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]
    })

    {:ok, view, _html} = live(conn, ~p"/sessions/long")
    assert has_element?(view, "#pages", "Page 1 of 2")

    {:ok, last, _html} = live(conn, ~p"/sessions/long?page=99999999999999999999")
    assert has_element?(last, "#pages", "Page 2 of 2")
    {:ok, first, _html} = live(conn, ~p"/sessions/long?page=abc")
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
end
