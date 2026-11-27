defmodule GearedWeb.MetricAgreementTest do
  # The demo seed locks the data tables, so this module does not run with others.
  use GearedWeb.ConnCase, async: false

  @moduletag :pull_requests
  @moduletag timeout: 180_000

  import ExUnit.CaptureIO
  import Phoenix.LiveViewTest

  alias Geared.Repo

  setup do
    capture_io(fn -> :ok = Geared.SampleData.load() end)
    :ok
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

  test "the pages show the same approvals, pull requests, spend and deliveries", %{conn: conn} do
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
  end

  test "the demo approvals by hand are inside a turn of their session" do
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
