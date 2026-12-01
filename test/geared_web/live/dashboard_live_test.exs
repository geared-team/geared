defmodule GearedWeb.DashboardLiveTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest
  import Geared.Fixtures

  test "shows new telemetry without a reload", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/spend?range=all")
    assert has_element?(view, "#empty")

    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    # Geared tells open pages about new data at most once in 10 s.
    Phoenix.PubSub.broadcast(Geared.PubSub, Geared.Activity.topic(), {:ingested, "logs"})

    refute has_element?(view, "#empty")
    assert has_element?(view, "#models", "claude-haiku-5-5")

    assert has_element?(
             view,
             "#answer-text",
             "Spend was <$0.01 at API list price in all the data."
           )

    assert has_element?(view, "#chart-cost svg")
  end

  test "the spend page and the person page open on the last 30 days", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    for path <- [~p"/spend", ~p"/people/ana@acme.dev"] do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, "#range-30d[aria-current]")
    end
  end

  test "shows a change only when data covers the previous period", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    {:ok, view, _html} = live(conn, ~p"/spend?range=30d")
    refute has_element?(view, "#answer-text", "than the 30 days before")
    assert has_element?(view, "#freshness", "The data does not cover the period before")
  end

  test "filters by agent", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    Geared.Ingest.ingest("logs", otlp("codex_logs"))

    {:ok, view, _html} = live(conn, ~p"/spend?range=all")
    assert has_element?(view, "#models", "Codex")

    view |> element("#agent-claude_code") |> render_click()
    refute has_element?(view, "#models", "Codex")
  end

  test "shows the month against the budget", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    {:ok, _} = Geared.Notify.save_setting(%{"budget_usd" => "10"})

    {:ok, view, _html} = live(conn, ~p"/spend?range=30d")
    # The two cards load after the page.
    render_async(view, 5_000)
    assert has_element?(view, "#burn-summary", "$10.00 budget")
    assert has_element?(view, "#burn svg")
    # The fixture spend is on one day: too little history for a forecast.
    assert has_element?(view, "#burn-thin", "Forecast needs 2 weeks of data. It has")
    assert has_element?(view, "#outlook-month", "needs 8 more weeks of data")
    assert has_element?(view, "#answer-forecast", "of the $10.00 budget is spent in")
    assert has_element?(view, "#budget-months-all tbody tr", "$10.00")
  end

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # A priced Claude Code request with 1,000 tokens.
  defp claude_request(session, team, cost, email \\ nil) do
    resource = if team, do: %{"attributes" => [attr("team.name", team)]}, else: %{}
    person = if email, do: [attr("user.email", email)], else: []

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
                    | person
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  test "the spend by person ends with Unassigned and exports, and a member sees no other person",
       %{conn: conn} do
    claude_request("p1", nil, 3.0, "ana@acme.dev")
    claude_request("p2", nil, 1.0)
    {:ok, _} = Geared.Seats.save(%{"claude_code" => "3"})

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d")
    assert has_element?(view, "#cost-by-person-table tbody tr:first-child", "ana@acme.dev")
    assert has_element?(view, "#cost-by-person-table tbody tr:first-child", "$3.00")
    assert has_element?(view, "#cost-by-person-unassigned", "$1.00")
    assert has_element?(view, "#person-coverage", "75%")
    assert has_element?(view, "#seats-claude_code", "3")

    csv = conn |> get("/export/spend-by-person?range=7d") |> response(200)
    assert csv =~ "ana@acme.dev,3.0,75.0"
    assert csv =~ "Unassigned,1.0,"

    member = Geared.AccountsFixtures.user_fixture(email: "bo@acme.dev", role: "member")
    member_conn = log_in_user(build_conn(), member)
    {:ok, view, _html} = live(member_conn, ~p"/spend?range=7d")
    assert has_element?(view, "#answer-text", "$4.00")
    assert has_element?(view, "#cost-by-person-hidden")
    refute render(view) =~ "ana@acme.dev"
    assert member_conn |> get("/export/spend-by-person?range=7d") |> response(403)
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

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d")

    # $3.00 for platform and $1.00 Unassigned add up to the spend of $4.00.
    assert has_element?(view, "#answer-text", "$4.00")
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

  test "the cost split by repository and by agent ends with Unassigned", %{conn: conn} do
    claude_request("c1", "platform", 3.0)
    claude_request("c2", nil, 1.0)

    Geared.Ingest.hook(
      %{
        "session_id" => "c1",
        "tool_use_id" => "toolu_c1",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main a07bb86] x"}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "git@github.com:acme/api.git",
        "x-geared-head" => "a07bb86e93222e276ea5f7b40607a5ed925b2f96"
      }
    )

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d")
    render_async(view, 5_000)

    # c2 has no repository: its $1.00 is Unassigned.
    assert has_element?(view, "#cost-split-acme-api", "$3.00")
    assert has_element?(view, "#cost-split-acme-api", "75.0%")
    assert has_element?(view, "#cost-split-unassigned", "$1.00")
    assert has_element?(view, "#cost-split-total", "$4.00")
    assert has_element?(view, "#split-coverage", "75%")

    view |> element("#split-agent") |> render_click()
    assert_patch(view, "/spend?range=7d&split=agent")
    render_async(view, 5_000)
    assert has_element?(view, "#cost-split-claude_code", "$4.00")
    assert has_element?(view, "#cost-split-unassigned", "$0.00")
  end
end
