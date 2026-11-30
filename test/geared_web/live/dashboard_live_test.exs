defmodule GearedWeb.DashboardLiveTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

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

  test "the usage page and the person page open on the last 30 days", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    for path <- [~p"/usage", ~p"/people/ana@acme.dev"] do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, "#range-30d[aria-current]")
    end
  end

  test "shows a change only when data covers the previous period", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    {:ok, view, _html} = live(conn, ~p"/usage?range=30d")
    refute has_element?(view, "#stat-cost", "new")
  end

  test "counts the pull requests of the hook links and their lines from GitHub", %{conn: conn} do
    url = "https://github.com/acme/api/pull/4242"

    Geared.Ingest.hook(
      %{
        "session_id" => "s-output",
        "tool_use_id" => "t-output",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    {:ok, view, _html} = live(conn, ~p"/usage?range=all")
    assert has_element?(view, "#stat-output", "0 / 1")
    refute has_element?(view, "#stat-output", "lines")

    pull_request!(%{
      url: url,
      repo: "acme/api",
      number: 4242,
      state: "open",
      additions: 10,
      deletions: 2,
      opened_at: DateTime.utc_now(:second),
      synced_at: DateTime.utc_now(:second)
    })

    {:ok, view, _html} = live(conn, ~p"/usage?range=all")
    assert has_element?(view, "#stat-output", "+10 / -2 lines")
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
    # The fixture spend is on one day: too little history for a forecast.
    assert has_element?(view, "#burn-thin", "Forecast needs 2 weeks of data. It has")
    assert has_element?(view, "#outlook-month", "needs 8 more weeks of data")
    assert has_element?(view, "#calendar-agent svg")
    assert has_element?(view, "#calendar-human svg")
    assert has_element?(view, "#calendar-off-hours", "Overnight and weekend agent time")
    assert has_element?(view, "#budget-months-all tbody tr", "$10.00")
  end

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # A priced Claude Code request with 1,000 tokens.
  defp claude_request(session, team, cost) do
    resource = if team, do: %{"attributes" => [attr("team.name", team)]}, else: %{}

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => resource,
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("request_id", "r-#{session}"),
                    attr("model", "claude-sonnet-5-5"),
                    attr("cost_usd", "#{cost}"),
                    attr("input_tokens", "1000")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  test "the cost tables end with Unassigned, and unpriced usage is never $0", %{conn: conn} do
    claude_request("c1", "platform", 3.0)
    claude_request("c2", nil, 1.0)
    Geared.AccountsFixtures.team_fixture("platform")

    # A Codex request of a model without a list price has no cost.
    Geared.Activity.insert(Geared.Activity.Event, [
      %{
        source: "otel",
        source_key: "codex-unpriced",
        agent: "codex",
        name: "codex.sse_event",
        kind: "request",
        session_id: "x1",
        time: DateTime.add(DateTime.utc_now(), -3600),
        data: %{"model" => "gpt-unlisted", "input_tokens" => 2000, "output_tokens" => 0},
        attributes: %{"team.name" => "platform"}
      }
    ])

    # Cursor sends hooks, but no tokens and no cost.
    Geared.Ingest.hook(%{"conversation_id" => "k1", "hook_event_name" => "stop"}, %{
      "x-geared-agent" => "cursor"
    })

    {:ok, view, _html} = live(conn, ~p"/usage?range=7d")

    # $3.00 for platform and $1.00 Unassigned add up to the spend of $4.00.
    assert has_element?(view, "#stat-cost", "$4.00")
    assert has_element?(view, "#cost-by-team", "platform")
    assert has_element?(view, "#cost-by-team", "$3.00")
    assert has_element?(view, "#cost-by-team", "Unassigned")
    assert has_element?(view, "#cost-by-team", "$1.00")
    assert has_element?(view, "#team-coverage", "75%")

    assert has_element?(view, "#models", "gpt-unlisted")
    assert has_element?(view, "#models", "not priced")
    assert has_element?(view, "#model-coverage", "100%")

    # 2,000 of the 4,000 tokens have a cost.
    assert has_element?(view, "#spend-priced-share", "50% of the tokens")
    assert has_element?(view, "#spend-priced-codex", "Codex: 1 session without a cost")
    assert has_element?(view, "#spend-priced-cursor", "Cursor: 1 session without a cost")
    refute has_element?(view, "#spend-priced-claude_code")
  end
end
