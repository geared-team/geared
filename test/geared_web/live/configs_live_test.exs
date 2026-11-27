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
end
