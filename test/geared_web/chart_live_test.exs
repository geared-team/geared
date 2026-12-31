defmodule GearedWeb.ChartLiveTest do
  use GearedWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  test "the output chart scales its guides and keeps overlapping people separately accessible" do
    for {hours, rate} <- [{9, "2.0"}, {90, "0.2"}] do
      rows =
        for name <- ["ana", "sam"] do
          %{person: name <> "@example.com", human_hours: hours, interactive: 20, team: name}
        end

      chart =
        render_component(&GearedWeb.ComparisonCharts.chart/1,
          id: "1b",
          data: %{rows: rows, previous: nil},
          params: %{},
          query: %{range: "30d"},
          teams: true
        )
        |> LazyHTML.from_fragment()

      assert Enum.count(LazyHTML.query(chart, "svg a circle")) == 2
      assert Enum.count(LazyHTML.query(chart, "svg text[aria-hidden]")) == 1

      guides =
        LazyHTML.query(chart, ".rate-guide text") |> Enum.map(&String.trim(LazyHTML.text(&1)))

      assert Enum.count(guides) == 4
      assert "#{rate} / h" in guides
    end
  end

  test "a member can open their time chart but cannot compare people or read someone else's chart",
       %{conn: conn} do
    member = user_fixture(role: "member", email: "one@acme.com")
    conn = log_in_user(conn, member)
    {:ok, view, _} = live(conn, "/people/one%40acme.com/charts/time")
    assert has_element?(view, "#chart-back", "one@acme.com")

    for path <- [
          "/people/two%40acme.com/charts/work",
          "/adoption/charts/cost?outcomes=1",
          "/spend/charts/people",
          "/attention/charts/hours"
        ] do
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, path)
    end
  end

  test "the comparison requires outcomes and keeps the date range when switching views", %{
    conn: conn
  } do
    conn = log_in_user(conn, user_fixture(role: "admin"))

    assert {:error, {:live_redirect, %{to: "/adoption?range=7d"}}} =
             live(conn, "/adoption/charts/cost?range=7d")

    {:ok, view, _} = live(conn, "/adoption/charts/cost?range=7d&outcomes=1")
    view |> element("#view-cost-spread") |> render_click()

    assert %URI{path: "/adoption/charts/cost-spread", query: query} =
             URI.parse(assert_patch(view))

    assert URI.decode_query(query) == %{"range" => "7d", "outcomes" => "1"}
    assert has_element?(view, "#chart-back[href*='outcomes=1'][href*='range=7d']")
  end

  test "the delivery drill keeps the person on chart links and excludes it from the team page", %{
    conn: conn
  } do
    conn = log_in_user(conn, user_fixture(role: "lead"))
    url = GearedWeb.ChartLinks.path("C4", %{person: "one@acme.com", range: "7d"})
    {:ok, view, _} = live(conn, url)

    assert has_element?(
             view,
             "#chart-detail a[href*='cost_band=low'][href*='person=one%40acme.com']"
           )

    assert has_element?(view, "#chart-back[href='/delivery?range=7d']")
  end

  test "a week link keeps the team and restricts the person page to the days in the selected period" do
    data = %{
      totals: [%{person: "one@acme.com"}],
      truncated: false,
      series: [
        %{
          from: "2026-11-24",
          to: "2026-11-29",
          label: "Nov 24*",
          values: %{"one@acme.com" => %{ratio: 0.3}}
        }
      ]
    }

    html =
      render_component(&GearedWeb.WeeklyCharts.chart/1,
        id: "C1",
        data: data,
        query: %{range: "30d", team: "web"}
      )

    [href] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#weekly-chart a")
      |> LazyHTML.attribute("href")

    assert %URI{path: "/people/one%40acme.com", query: query} = URI.parse(href)

    assert URI.decode_query(query) == %{
             "team" => "web",
             "from" => "2026-11-24",
             "to" => "2026-11-29"
           }
  end
end
