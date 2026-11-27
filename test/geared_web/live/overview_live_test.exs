defmodule GearedWeb.OverviewLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  setup do
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", "s1"),
                    attr("user.email", "ana@acme.dev"),
                    attr("request_id", "r1"),
                    attr("cost_usd", "2.5")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    :ok
  end

  test "the overview answers the three questions and draws the maps", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#ratio")
    assert has_element?(view, "#friction", "$2.50")
    assert has_element?(view, "#slip")
    assert has_element?(view, "#leverage-map")
    assert has_element?(view, "#cost-sankey-type")
    refute has_element?(view, "#connect-first")
  end

  test "the Cost answer shows the seat cost, or a link to set seat prices", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/?range=7d")
    assert has_element?(view, ~s(#friction-no-seat-price a[href="/settings"]))

    {:ok, _} = Geared.Seats.save(%{"claude_code" => "2", "claude_code_price" => "50"})

    # The whole previous calendar month costs exactly the seat prices.
    first =
      Date.utc_today() |> Date.beginning_of_month() |> Date.add(-1) |> Date.beginning_of_month()

    last = Date.end_of_month(first)

    {:ok, view, _html} =
      live(conn, ~p"/?#{%{from: Date.to_iso8601(first), to: Date.to_iso8601(last)}}")

    assert has_element?(view, "#friction", "Seats cost $100.00 in this period.")
    refute has_element?(view, "#friction-no-seat-price")
  end

  test "a custom range of days shows only the data of those days", %{conn: conn} do
    today = Date.to_iso8601(Date.utc_today())
    yesterday = Date.utc_today() |> Date.add(-1) |> Date.to_iso8601()

    {:ok, view, _html} = live(conn, ~p"/?#{%{from: yesterday, to: yesterday, team: "platform"}}")
    refute has_element?(view, "#friction", "$2.50")
    assert has_element?(view, ~s(#date-range[data-custom="true"]))
    refute has_element?(view, ~s(#range-30d[aria-current]))

    # The team pills keep the custom range.
    assert has_element?(view, ~s(a[href*="from=#{yesterday}"]), "All teams")

    {:ok, view, _html} = live(conn, ~p"/?#{%{from: yesterday, to: today}}")
    assert has_element?(view, "#friction", "$2.50")
  end

  test "a waste node of the cost flow links to its sessions", %{conn: conn} do
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.tool_result"},
                  "attributes" => [
                    attr("session.id", "s1"),
                    attr("tool_name", "Edit"),
                    attr("success", "true"),
                    attr("tool_use_id", "t1")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#cost-waste", "$2.50")

    href =
      view
      |> element(~s(#cost-sankey-type-table a[href^="/waste?"]))
      |> render()
      |> then(&Regex.run(~r/href="([^"]+)"/, &1))
      |> List.last()

    {:ok, waste, _html} = live(conn, String.replace(href, "&amp;", "&"))
    assert has_element?(waste, "#waste-s1", "$2.50")

    # The waterfall step of the same waste goes to the same list.
    assert has_element?(
             view,
             ~s(#spend-waterfall-no_commit_code a[href="#{String.replace(href, "&amp;", "&")}"])
           )
  end

  test "without agent data, the overview points to the setup page", %{conn: conn} do
    Geared.Repo.delete_all(Geared.Activity.Event)
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, ~s(#connect-first a[href="/setup"]))
  end

  test "people link to a page for each person with their loom", %{conn: conn} do
    {:ok, people, _html} = live(conn, ~p"/people")
    assert has_element?(people, "#session-loom")
    assert has_element?(people, ~s(a[href^="/people/ana"]))

    {:ok, person, _html} = live(conn, ~p"/people/ana@acme.dev")
    assert has_element?(person, "#person-loom")
    assert has_element?(person, "#friction", "$2.50")
    assert has_element?(person, "#trim")
    assert has_element?(person, "#attention")
    assert has_element?(person, "#leverage-map")

    {:ok, context, _html} = live(conn, ~p"/context?person=ana@acme.dev")
    assert has_element?(context, "#by-type")
  end
end
