defmodule GearedWeb.DashboardLiveTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  import Geared.Fixtures

  test "speed and cache keep the agent and range and separate missing speeds", %{conn: conn} do
    events =
      for {speed, agent} <- [{"fast", "claude_code"}, {nil, "claude_code"}, {"normal", "codex"}] do
        %{
          source: "otel",
          source_key: "speed-#{speed}",
          agent: agent,
          name: "claude_code.api_request",
          kind: "request",
          session_id: "usage-#{speed}",
          time: DateTime.add(DateTime.utc_now(), -300),
          data: %{
            "model" => "claude-opus-5-5",
            "speed" => speed,
            "cache_read_tokens" => 200_000,
            "cache_creation_tokens" => 100_000,
            "cache_creation_1h_tokens" => 60_000,
            "cache_creation_5m_tokens" => 40_000,
            "output_tokens" => 1000
          },
          attributes: %{}
        }
      end

    Geared.Activity.insert(Geared.Activity.Event, events)
    {:ok, dashboard, _} = live(conn, ~p"/spend?range=7d&agent=claude_code")
    assert has_element?(dashboard, "#token-usage[href*='range=7d'][href*='agent=claude_code']")
    {:ok, view, _} = live(conn, ~p"/spend/usage?range=7d&agent=claude_code")
    render_async(view, 5000)
    assert has_element?(view, "#speed-fast", "$0.74")
    assert has_element?(view, "#speed-unknown", "Not reported")
    refute has_element?(view, "#speed-normal")
    assert has_element?(view, "#cache-cost", "$1.44")
    assert has_element?(view, "#request-coverage", "1 of 2")
    assert has_element?(view, "#back-to-cost[href*='range=7d'][href*='agent=claude_code']")
  end

  test "shows new telemetry without a reload", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/spend?range=all&split=model")
    assert has_element?(view, "#empty")

    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    send(view.pid, {:ingested, "logs"})

    refute has_element?(view, "#empty")
    render_async(view, 5_000)
    assert has_element?(view, "#spend-table", "claude-haiku-5-5")

    assert has_element?(
             view,
             "#answer-text",
             "<$0.01 based on agent estimates or API list prices in all the data."
           )

    assert has_element?(view, "#chart-cost svg")
  end

  test "the Token cost page and the person page open on the last 30 days", %{conn: conn} do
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
    assert has_element?(view, "#freshness", "Insufficient data for the period before")
  end

  test "filters by agent", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    Geared.Ingest.ingest("logs", otlp("codex_logs"))

    {:ok, view, _html} = live(conn, ~p"/spend?range=all&split=model")
    render_async(view, 5_000)
    assert has_element?(view, "#spend-table", "Codex")

    view |> element("#agent-claude_code") |> render_click()
    render_async(view, 5_000)
    refute has_element?(view, "#spend-table", "Codex")
  end

  test "shows the month against the budget", %{conn: conn} do
    claude_request("s1", nil, 2.5)
    {:ok, _} = Geared.Notify.save_setting(%{"budget_usd" => "10"})

    {:ok, view, _html} = live(conn, ~p"/spend?range=30d")
    # The card loads after the page.
    render_async(view, 5_000)
    assert has_element?(view, "#burn-summary", "$10.00 budget")
    assert has_element?(view, "#burn svg")
    # The spend is on one recent day: too little history for a forecast.
    assert has_element?(view, "#burn-thin", "Forecast needs 2 weeks of data. It has")
    assert has_element?(view, "#outlook-month", "more weeks of data")
    assert has_element?(view, "#answer-forecast", "of the $10.00 budget")
  end

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # A priced Claude Code request with 1,000 tokens.
  defp claude_request(session, team, cost, email \\ nil, plan \\ nil) do
    resource = if team, do: %{"attributes" => [attr("team.name", team)]}, else: %{}
    person = if email, do: [attr("user.email", email)], else: []
    person = if plan, do: [attr("anthropic.plan", plan) | person], else: person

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

  # The text of each cell of the main table, row by row.
  defp rows(conn, split) do
    {:ok, view, _html} = live(conn, "/spend?range=7d" <> split)
    render_async(view, 5_000)

    for tr <- view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#spend-table tr") do
      for cell <- LazyHTML.query(tr, "th, td"), do: cell |> LazyHTML.text() |> String.trim()
    end
  end

  # The rows of the cards that the table replaced, read from the page
  # before the change (commit cfcc999), with the same fixture.
  test "each breakdown keeps the numbers of the card that it replaced", %{conn: conn} do
    claude_request("c1", "platform", 3.0, "ana@acme.dev", "max")
    claude_request("c2", nil, 1.0)
    claude_request("c3", nil, 0.5, "bo@acme.dev")
    Geared.AccountsFixtures.team_fixture("platform")
    url = "https://github.com/acme/api/pull/7"

    Geared.Ingest.hook(
      %{
        "session_id" => "c1",
        "tool_use_id" => "c1-pr",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-repo" => "git@github.com:acme/api.git"}
    )

    now = DateTime.utc_now(:second)

    pull_request!(%{
      url: url,
      repo: "acme/api",
      number: 7,
      state: "merged",
      title: "Fix the cache",
      issue_keys: ["ENG-7", "ENG-8"],
      opened_at: DateTime.add(now, -1800),
      merged_at: DateTime.add(now, -600),
      closed_at: DateTime.add(now, -600),
      synced_at: now
    })

    assert rows(conn, "") == [
             ["Person", "Token cost (USD)", "Share of token cost (%)"],
             ["ana@acme.dev", "$3.00", "66.7%"],
             ["bo@acme.dev", "$0.50", "11.1%"],
             ["Unassigned", "$1.00", "22.2%"]
           ]

    assert rows(conn, "&split=model") == [
             ["Model", "Agent", "Tokens", "Token cost (USD)"],
             ["claude-sonnet-5-5", "Claude Code", "3.0k", "$4.50"]
           ]

    assert rows(conn, "&split=repo") == [
             ["Repository", "Sessions", "Token cost (USD)", "Share of token cost (%)"],
             ["acme/api", "1", "$3.00", "66.7%"],
             ["Unassigned", "–", "$1.50", "33.3%"],
             ["All sessions", "", "$4.50", ""]
           ]

    assert rows(conn, "&split=agent") == [
             ["Agent", "Sessions", "Token cost (USD)", "Share of token cost (%)"],
             ["Claude Code", "3", "$4.50", "100.0%"],
             ["All sessions", "", "$4.50", ""]
           ]

    # c1 splits its $3.00 across the two keys of its pull request.
    assert rows(conn, "&split=issue") == [
             ["Issue", "Pull requests", "Merged", "Token cost (USD)", "Share of token cost (%)"],
             ["ENG-7", "1", "1", "$1.50", "33.3%"],
             ["ENG-8", "1", "1", "$1.50", "33.3%"],
             ["Unassigned", "–", "–", "$1.50", "33.3%"],
             ["All sessions", "", "", "$4.50", ""]
           ]

    # A row opens its sessions, and the drill starts with the cost of the row.
    {:ok, spend, _html} = live(conn, ~p"/spend?range=7d&split=issue")
    render_async(spend, 5_000)
    assert has_element?(spend, ~s(a[href="/sessions?issue=ENG-7&range=7d"]))

    assert has_element?(
             spend,
             "#spend-unassigned-note",
             "without a pull request with an issue key"
           )

    {:ok, sessions, _html} = live(conn, ~p"/sessions?range=7d&issue=ENG-7")
    assert has_element?(sessions, "#answer-text", "ENG-7 cost $1.50 in 1 session")
    {:ok, spend, _html} = live(conn, ~p"/spend?range=7d&split=agent")
    render_async(spend, 5_000)
    assert has_element?(spend, ~s(a[href="/sessions?agent=claude_code&range=7d"]))

    assert rows(conn, "&split=team") == [
             ["Team", "Token cost (USD)", "Share of token cost (%)"],
             ["platform", "$3.00", "66.7%"],
             ["Unassigned", "$1.50", "33.3%"]
           ]

    # Claude Code sends the plan of c1. The other sessions sent none.
    assert rows(conn, "&split=plan") == [
             ["Plan", "Token cost (USD)", "Share of token cost (%)"],
             ["Max subscription", "$3.00", "66.7%"],
             ["No plan sent", "$1.50", "33.3%"]
           ]

    # The export follows the switch and keeps the footer rows last.
    csv = conn |> get("/export/spend?range=7d&split=issue") |> response(200)

    assert csv =~
             "Issue,Pull requests,Merged,Token cost (USD),Estimated (USD),Share of token cost (%)\r\nENG-7,1,1,1.50,0.00,33.3333\r\nENG-8,1,1,1.50,0.00,33.3333\r\n"

    csv = conn |> get("/export/spend?range=7d&split=repo&sort=spend&dir=asc") |> response(200)
    assert csv =~ "acme/api,1,3.00,0.00,66.6667"
    assert csv =~ ~r/Unassigned,,1.50,0.00,33.3333\r\nAll sessions,,4.50,0.00,\r\n$/
  end

  test "the Token cost table and its CSV mark the estimated cost", %{conn: conn} do
    claude_request("c1", nil, 3.0, "ana@acme.dev")

    # Codex sends tokens and no cost: 1M input tokens of gpt-5.6-terra at
    # the long context rate of $4 per million.
    Geared.Activity.insert(Geared.Activity.Event, [
      %{
        source: "otel",
        source_key: "codex-estimated",
        agent: "codex",
        name: "codex.sse_event",
        kind: "request",
        session_id: "x1",
        time: DateTime.add(DateTime.utc_now(), -3600),
        data: %{"model" => "gpt-5.6-terra", "input_tokens" => 1_000_000},
        attributes: %{"user.email" => "bo@acme.dev"}
      }
    ])

    assert rows(conn, "&sort=spend&dir=desc") == [
             ["Person", "Token cost (USD)", "Estimated (USD)", "Share of token cost (%)"],
             ["bo@acme.dev", "$4.00", "$4.00", "57.1%"],
             ["ana@acme.dev", "$3.00", "–", "42.9%"]
           ]

    assert ["gpt-5.6-terra", "Codex", "1.0M", "$4.00", "$4.00"] in rows(conn, "&split=model")

    csv = conn |> get("/export/spend?range=7d&split=model") |> response(200)
    assert csv =~ "Model,Agent,Tokens,Token cost (USD),Estimated (USD)\r\n"
    assert csv =~ "gpt-5.6-terra,Codex,1000000,4.00,4.00\r\n"
    assert csv =~ "claude-sonnet-5-5,Claude Code,1000,3.00,0.00\r\n"

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d")

    assert has_element?(
             view,
             "#spend-priced-estimated",
             "$4.00 (57%) estimated from token counts"
           )
  end

  test "the switch keeps the drill links and resets the sort", %{conn: conn} do
    claude_request("p1", nil, 3.0, "ana@acme.dev")

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d&sort=spend&dir=asc")
    render_async(view, 5_000)
    assert has_element?(view, ~s(#spend-ana-acme-dev a[href="/people/ana%40acme.dev?range=7d"]))
    assert has_element?(view, ~s(#costliest-sessions[href*="sort=cost"]))

    view |> element("#split-model") |> render_click()
    assert_patch(view, "/spend?range=7d&split=model")
    render_async(view, 5_000)

    assert has_element?(
             view,
             ~s(#spend-claude-sonnet-5-5-claude_code a[href*="/sessions?"][href*="model=claude-sonnet-5-5"])
           )

    assert has_element?(view, "#spend-table-export[href*=\"split=model\"]")

    # The rows of the old breakdown never render with the columns of the
    # new one, also before the new rows load.
    for split <- ~w(issue person repo agent model) do
      view |> element("#split-#{split}") |> render_click()
      render_async(view, 5_000)
      assert has_element?(view, "#split-#{split}[aria-current]")
    end
  end

  test "the token cost by person ends with Unassigned and exports, and a member sees no other person",
       %{conn: conn} do
    claude_request("p1", nil, 3.0, "ana@acme.dev")
    claude_request("p2", nil, 1.0)

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d")
    render_async(view, 5_000)
    assert has_element?(view, "#spend-table tbody tr:first-child", "ana@acme.dev")
    assert has_element?(view, "#spend-table tbody tr:first-child", "$3.00")
    assert has_element?(view, "#spend-unassigned", "$1.00")
    assert has_element?(view, "#spend-coverage", "75%")

    # By month is a view of the same table, with the total of each month.
    view |> element("#view-months") |> render_click()
    assert_patch(view, "/spend?range=7d&view=months")
    render_async(view, 5_000)
    refute has_element?(view, "#spend-table")
    assert has_element?(view, "#spend-months-total", "$4.00")
    assert has_element?(view, "#spend-months-unassigned", "$1.00")

    csv = conn |> get("/export/spend?range=7d") |> response(200)
    assert csv =~ "ana@acme.dev,3.00,0.00,75.0"
    assert csv =~ "Unassigned,1.00,0.00,25.0"

    member = Geared.AccountsFixtures.user_fixture(email: "bo@acme.dev", role: "member")
    member_conn = log_in_user(build_conn(), member)
    {:ok, view, _html} = live(member_conn, ~p"/spend?range=7d")
    render_async(view, 5_000)
    assert has_element?(view, "#answer-text", "$4.00")
    assert has_element?(view, "#spend-hidden")
    refute has_element?(view, "#costliest-sessions")
    refute render(view) =~ "ana@acme.dev"
    assert member_conn |> get("/export/spend?range=7d") |> response(403)
    assert member_conn |> get("/export/cost-lines?range=7d") |> response(403)
    refute has_element?(view, "#cost-lines-export")
    {:ok, view, _html} = live(member_conn, ~p"/spend?range=7d&view=months")
    render_async(view, 5_000)
    assert has_element?(view, "#spend-hidden")
    refute has_element?(view, "#spend-months-table")
    # The other breakdowns have no person, so a member sees them.
    assert member_conn |> get("/export/spend?range=7d&split=model") |> response(200)
  end

  test "a zero cost with tokens uses the model list price", %{conn: conn} do
    claude_request("zero-cost", nil, 0.0)
    {:ok, view, _} = live(conn, ~p"/spend?range=7d")
    assert has_element?(view, "#spend-headline", "<$0.01")
    assert has_element?(view, "#spend-priced-estimated", "100%")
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

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d&split=team")
    render_async(view, 5_000)

    # $3.00 for platform and $1.00 Unassigned add up to the token cost of $4.00.
    # The Codex tokens have no price, so the token cost is at least that.
    assert has_element?(view, "#spend-headline", "At least $4.00")
    assert has_element?(view, "#spend-platform", "$3.00")
    assert has_element?(view, "#spend-unassigned", "$1.00")
    assert has_element?(view, "#spend-coverage", "75%")

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d&split=model")
    render_async(view, 5_000)
    assert has_element?(view, "#spend-gpt-unlisted-codex", "not priced")
    assert has_element?(view, "#spend-coverage", "100%")

    # 2,000 of the 4,000 tokens have a cost.
    assert has_element?(view, "#spend-priced-share", "50% of the tokens")

    # The home total, its Markdown and the digest read the same cell.
    {:ok, home, _html} = live(conn, ~p"/?range=7d")
    render_async(home, 5_000)
    assert has_element?(home, "#total-spend-value", "≥ $4.00")
    assert has_element?(home, ~s(#total-spend-at-least a[href^="/spend?"][href*="range=7d"]))
    assert has_element?(home, "#home-markdown", "≥ $4.00")

    assert "platform" |> Geared.Notify.digest() |> Geared.Notify.Digest.text() =~
             "Token cost: ≥ $3.00"

    assert has_element?(view, "#spend-priced-codex", "Codex: 1 session without a cost")
    assert has_element?(view, "#spend-priced-cursor", "Cursor: 1 session without a cost")
    refute has_element?(view, "#spend-priced-claude_code")

    assert has_element?(view, "#chart-cost td[data-csv='']", "Not priced")
    assert has_element?(view, "#chart-cost title", "Cursor: Not priced")

    {:ok, cursor, _} = live(conn, ~p"/spend?range=7d&agent=cursor")
    assert has_element?(cursor, "#spend-headline", "Not priced")
    refute has_element?(cursor, "#answer-forecast")

    # By month shows no cost for a month with requests but no priced one.
    {:ok, view, _html} = live(conn, ~p"/spend?range=7d&agent=codex&view=months&split=model")
    render_async(view, 5_000)
    assert has_element?(view, "#spend-months-gpt-unlisted td:last-child", "–")
    assert has_element?(view, "#spend-months-total td:last-child", "–")
  end

  test "by month keeps the 15 people with the highest spend and adds up the others", %{
    conn: conn
  } do
    for i <- 1..17, do: claude_request("m#{i}", nil, i * 1.0, "p#{i}@acme.dev")

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d&view=months")
    render_async(view, 5_000)

    assert has_element?(view, "#spend-months-p17-acme-dev")
    refute has_element?(view, "#spend-months-p2-acme-dev")
    # People 1 and 2 spent $1.00 and $2.00, and all 17 spent $153.00.
    assert has_element?(view, "#spend-months-others", "2 others")
    assert has_element?(view, "#spend-months-others td:last-child", "$3.00")
    assert has_element?(view, "#spend-months-total td:last-child", "$153.00")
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

    {:ok, view, _html} = live(conn, ~p"/spend?range=7d&split=repo")
    render_async(view, 5_000)

    # c2 has no repository: its $1.00 is Unassigned.
    assert has_element?(view, "#spend-acme-api", "$3.00")
    assert has_element?(view, "#spend-acme-api", "75.0%")
    assert has_element?(view, "#spend-unassigned", "$1.00")
    assert has_element?(view, "#spend-total", "$4.00")
    assert has_element?(view, "#spend-coverage", "75%")

    view |> element("#split-agent") |> render_click()
    assert_patch(view, "/spend?range=7d&split=agent")
    render_async(view, 5_000)
    assert has_element?(view, "#spend-claude_code", "$4.00")
    # All the token cost has an agent, so no Unassigned row and no rest.
    refute has_element?(view, "#spend-unassigned")
    assert has_element?(view, "#spend-coverage", "100%")
    refute has_element?(view, "#spend-coverage", "Unassigned")
  end
end
