defmodule GearedWeb.ConfigsLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "shows the configurations of the selected range, 30 days by default", %{conn: conn} do
    at = DateTime.add(DateTime.utc_now(), -10 * 86_400)

    Geared.Ingest.hook(
      %{
        "session_id" => "s1",
        "hook_event_name" => "SessionStart",
        "geared_config" => %{"CLAUDE.md" => "0123456789abcdef"}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )

    {:ok, view, _html} = live(conn, ~p"/configs")
    assert has_element?(view, "#configs td", "CLAUDE.md")
    assert has_element?(view, "#configs td", "Low confidence: 1 session")

    {:ok, view, _html} = live(conn, ~p"/configs?range=7d")
    refute has_element?(view, "#configs td", "CLAUDE.md")
  end

  test "an empty card names the missing configuration and links the health page", %{conn: conn} do
    at = "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600), :nanosecond)}"
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => at,
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr.("session.id", "s-no-config"),
                    attr.("user.email", "nora@example.com"),
                    attr.("model", "claude-opus-5-5")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    {:ok, view, _html} = live(conn, ~p"/configs")
    assert has_element?(view, "#configs-gap", "Configuration is missing for 1 of 1 people.")
    assert has_element?(view, ~s(#configs-gap a[href="/health"]))
  end
end
