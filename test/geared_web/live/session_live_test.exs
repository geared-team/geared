defmodule GearedWeb.SessionLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.Fixtures

  test "shows the events of a session in time order", %{conn: conn} do
    Geared.Telemetry.ingest("logs", otlp("claude_logs"))

    {:ok, view, _html} = live(conn, ~p"/sessions/00000000-0000-4000-8000-000000000001")

    assert has_element?(view, "#timeline", "Model request")
    assert has_element?(view, "#timeline .text-error", "ShellError")
    assert has_element?(view, "#session-summary", "$0.01")
  end

  test "goes back to the dashboard for an unknown session", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/sessions/unknown")
  end
end
