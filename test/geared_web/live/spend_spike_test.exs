defmodule GearedWeb.SpendSpikeTest do
  # Changes the global time zone setting, so it cannot run with other tests.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  alias Geared.Activity

  setup do
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")
    on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)
  end

  # One priced request of `agent` with `cost` at `at`.
  defp request(agent, id, cost, at) do
    Activity.insert(Activity.Event, [
      %{
        source: "otel",
        source_key: id,
        agent: agent,
        name: "api_request",
        kind: "request",
        session_id: id,
        time: DateTime.add(at, 0, :microsecond),
        data: %{"model" => "claude-sonnet-5-5", "cost_usd" => cost, "input_tokens" => 1000},
        attributes: %{}
      }
    ])
  end

  test "the spend page names the spike day of its agent and links its sessions", %{conn: conn} do
    # $10 a day for each agent from Nov 6 to Nov 20, at noon in Sao Paulo.
    for d <- 6..20, agent <- ~w(claude_code codex) do
      at = DateTime.new!(Date.new!(2026, 11, d), ~T[15:00:00], "Etc/UTC")
      request(agent, "#{agent}-#{d}", 10.0, at)
    end

    # Codex spends $100 more at 22:30 on Nov 20 in Sao Paulo, which is
    # 01:30 on Nov 21 in UTC.
    request("codex", "codex-spike", 100.0, ~U[2026-11-21 01:30:00Z])

    {:ok, view, _html} = live(conn, ~p"/spend?from=2026-11-15&to=2026-11-21")
    render_async(view, 5_000)

    # Nov 20 has $120, 6 times the median day of $20 before it.
    assert has_element?(
             view,
             "#spend-spike",
             "Spend was far above normal on Nov 20: $120.00, 6.0 times the median day before it."
           )

    assert has_element?(
             view,
             ~s(#spend-spike-link[href^="/sessions?"][href*="from=2026-11-20"][href*="to=2026-11-20"])
           )

    # The sentence and the column of the day come from two queries, and
    # they agree. The table of the chart has a row for each of the 7 days.
    rows =
      view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#chart-cost-rows tbody tr")

    assert Enum.count(rows) == 7

    day =
      Enum.find(rows, fn row ->
        Enum.count(LazyHTML.query(row, ~s(td[data-csv="2026-11-20T00:00:00"]))) == 1
      end)

    assert day |> LazyHTML.query("td:last-child") |> LazyHTML.attribute("data-csv") == ["120.00"]

    # The spend of a day counts the whole local day, so a window that starts
    # in the middle of Nov 20 has its first spike day from Nov 21 on.
    window = %{teams: :all, agent: nil, until: ~U[2026-11-22 03:00:00Z]}
    from_midnight = Map.put(window, :since, ~U[2026-11-20 03:00:00Z])
    from_ten = Map.put(window, :since, ~U[2026-11-20 13:00:00Z])
    assert [%{day: ~D[2026-11-20]}] = Geared.Analytics.Burn.spike_days(from_midnight)
    assert Geared.Analytics.Burn.spike_days(from_ten) == []

    # Only Codex had the spike, so the page of Claude Code has no sentence.
    {:ok, view, _html} = live(conn, ~p"/spend?from=2026-11-15&to=2026-11-21&agent=claude_code")
    render_async(view, 5_000)
    assert has_element?(view, "#chart-cost svg")
    refute has_element?(view, "#spend-spike")

    # Every token has a price, so no total says "at least".
    assert has_element?(view, "#answer-text", "Spend was $")
    {:ok, home, _html} = live(conn, ~p"/?from=2026-11-15&to=2026-11-21")
    render_async(home, 5_000)
    assert has_element?(home, "#total-spend-value", "$")
    refute has_element?(home, "#total-spend-at-least")
  end
end
