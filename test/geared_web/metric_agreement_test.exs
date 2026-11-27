defmodule GearedWeb.MetricAgreementTest do
  # The demo seed locks the data tables, so this module does not run with others.
  use GearedWeb.ConnCase, async: false

  @moduletag :pull_requests
  @moduletag timeout: 180_000

  import ExUnit.CaptureIO
  import Phoenix.LiveViewTest

  alias Geared.Repo

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # A real Claude Code shape: a prompt, then a plan that a person approves.
  # The turn table counts a plan approval apart, and /permissions counts it.
  defp plan_approval(at) do
    record = fn name, time, extra ->
      %{
        "timeUnixNano" => "#{DateTime.to_unix(time, :nanosecond)}",
        "body" => %{"stringValue" => "claude_code.#{name}"},
        "attributes" =>
          [attr("session.id", "plan-approval"), attr("user.email", "ana@acme.dev")] ++ extra
      }
    end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                record.("user_prompt", at, [attr("prompt_length", "120")]),
                record.("tool_decision", DateTime.add(at, 30), [
                  attr("tool_name", "ExitPlanMode"),
                  attr("tool_use_id", "plan-1"),
                  attr("decision", "accept"),
                  attr("source", "user_temporary")
                ])
              ]
            }
          ]
        }
      ]
    })
  end

  defp text(view, selector), do: view |> element(selector) |> render() |> strip()

  defp strip(html),
    do: html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.replace(~r/\s+/, " ")

  defp number(text, regex) do
    [n] = Regex.run(regex, text, capture: :all_but_first)
    n |> String.replace(",", "") |> String.to_integer()
  end

  defp money(text, regex) do
    [n] = Regex.run(regex, text, capture: :all_but_first)
    n |> String.replace(",", "") |> String.to_float()
  end

  test "the pages agree on the shared metrics of one seed, with labels from the registry",
       %{conn: conn} do
    capture_io(fn -> :ok = Geared.SampleData.load() end)
    # The rollup job builds the sessions, as on a running server.
    Geared.Rollups.run()
    plan_approval(DateTime.add(DateTime.utc_now(), -3600))

    {:ok, overview, _} = live(conn, ~p"/?range=30d")
    {:ok, attention, _} = live(conn, ~p"/attention?range=30d")
    {:ok, permissions, _} = live(conn, ~p"/permissions?range=30d")
    {:ok, usage, _} = live(conn, ~p"/usage?range=30d")
    {:ok, outcomes, _} = live(conn, ~p"/outcomes?range=30d")

    approvals = number(text(permissions, "#total-by-hand"), ~r/([\d,]+)/)
    assert approvals > 0

    assert number(
             text(overview, "#attention"),
             ~r/Approvals by hand (?:[\d.]+ \/ session )?([\d,]+)/
           ) == approvals

    assert number(text(attention, "#attention-approvals"), ~r/([\d,]+)/) == approvals

    pull_requests = number(text(outcomes, "#stat-opened"), ~r/Agent pull requests\D*([\d,]+)/)
    assert pull_requests > 0
    assert number(text(usage, "#stat-output"), ~r/[\d,]+ \/ ([\d,]+)/) == pull_requests

    spend = money(text(usage, "#stat-cost"), ~r/\$([\d,]+\.\d\d)/)
    assert spend > 0
    assert money(text(overview, "#friction"), ~r/spent \$([\d,]+\.\d\d)/) == spend
    assert money(text(overview, "#cost-waste"), ~r/of \$([\d,]+\.\d\d)/) == spend

    deliveries = number(text(overview, "#friction"), ~r/for ([\d,]+) changes/)
    assert deliveries > 0

    by_team =
      for row <-
            overview
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query("[id^=by-team-] td:nth-child(2)") do
        row |> LazyHTML.text() |> String.trim() |> String.to_integer()
      end

    assert Enum.sum(by_team) == deliveries

    [interactive, autonomous] =
      Regex.run(~r/Deliveries\s*([\d,]+)\s*·\s*([\d,]+)/, text(overview, "#modes-deliveries"),
        capture: :all_but_first
      )
      |> Enum.map(&String.to_integer/1)

    assert interactive + autonomous == deliveries

    assert number(text(attention, "#attention-autonomous"), ~r/with ([\d,]+) deliveries/) ==
             autonomous

    # The labels of the overview and the person page come from the registry.
    {:ok, person, _} = live(conn, ~p"/people/ana@acme.dev?range=30d")

    for view <- [overview, person],
        {id, metric} <- [ratio: :leverage, friction: :cost_per_change, slip: :escape_rate] do
      assert has_element?(view, "##{id}-metric", GearedWeb.Metrics.label(metric))
    end

    assert has_element?(
             overview,
             "#by-team-head-interactive_deliveries",
             "Interactive deliveries"
           )

    assert has_element?(
             overview,
             "#by-team-head-leverage",
             "interactive deliveries per human hour"
           )

    # The days of a period add up to its total, so the bootstrap resamples
    # the whole period.
    now = DateTime.utc_now()

    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      person: nil,
      agent: nil
    }

    period = Geared.Analytics.period(filters)

    for total <- [period.overview.total, period.previous] do
      assert length(total.days) == 8
      assert Enum.sum_by(total.days, & &1.deliveries) == total.deliveries

      assert Enum.sum_by(total.days, & &1.interactive) ==
               total.deliveries - total.autonomous_deliveries

      assert_in_delta Enum.sum_by(total.days, & &1.spend), total.spend, 1.0e-6
      assert_in_delta Enum.sum_by(total.days, & &1.hours), total.human_hours, 1.0e-6
    end

    assert {low, high} = period.context.intervals.leverage
    assert low < high

    # As in real captures, every approval by hand of the seed is inside a turn.
    %{rows: [[outside]]} =
      Repo.query!("""
      SELECT count(*) FROM events d
      WHERE d.kind = 'tool_decision' AND d.data->>'decided_by' = 'user'
        AND NOT EXISTS (
          SELECT 1 FROM events p
          WHERE p.session_id = d.session_id AND p.kind IN ('prompt', 'turn_start') AND p.time <= d.time
        )
      """)

    assert outside == 0
  end
end
