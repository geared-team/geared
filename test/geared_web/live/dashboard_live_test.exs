defmodule GearedWeb.DashboardLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.Fixtures

  test "shows new telemetry without a reload", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/?range=all")
    refute has_element?(view, "#cost-by-model", "claude-haiku-5-5")

    Geared.Telemetry.ingest("metrics", otlp("claude_metrics"))

    assert has_element?(view, "#cost-by-model", "claude-haiku-5-5")
    assert has_element?(view, "#stat-cost", "$0.01")
  end
end
