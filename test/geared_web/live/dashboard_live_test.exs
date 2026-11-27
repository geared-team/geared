defmodule GearedWeb.DashboardLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.Fixtures

  test "shows new telemetry without a reload", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/usage?range=all")
    assert has_element?(view, "#empty")

    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    # Geared tells open pages about new data at most once in 10 s.
    Phoenix.PubSub.broadcast(Geared.PubSub, Geared.Activity.topic(), {:ingested, "logs"})

    refute has_element?(view, "#empty")
    assert has_element?(view, "#models", "claude-haiku-5-5")
    assert has_element?(view, "#stat-cost", "$0.01")
    assert has_element?(view, "#chart-tokens svg")
  end

  test "shows a change only when data covers the previous period", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    {:ok, view, _html} = live(conn, ~p"/usage?range=30d")
    refute has_element?(view, "#stat-cost", "new")
  end

  test "filters by agent", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    Geared.Ingest.ingest("logs", otlp("codex_logs"))

    {:ok, view, _html} = live(conn, ~p"/usage?range=all")
    assert has_element?(view, "#models", "Codex")

    view |> element("#agent-claude_code") |> render_click()
    refute has_element?(view, "#models", "Codex")
  end

  test "shows the month against the budget and the activity calendar", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    {:ok, _} = Geared.Notify.save_setting(%{"budget_usd" => "10"})

    {:ok, view, _html} = live(conn, ~p"/usage?range=30d")
    # The two cards load after the page.
    render_async(view)
    assert has_element?(view, "#burn-summary", "$10.00 budget")
    assert has_element?(view, "#burn svg")
    assert has_element?(view, "#calendar-agent svg")
    assert has_element?(view, "#calendar-human svg")
    assert has_element?(view, "#calendar-off-hours", "Overnight and weekend agent time")
  end
end
