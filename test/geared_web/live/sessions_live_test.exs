defmodule GearedWeb.SessionsLiveTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One priced request for each `{session, email, cost}`, in one payload
  # of `team`.
  defp sessions(team, rows) do
    records =
      for {id, email, cost} <- rows do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr("session.id", id),
            attr("user.email", email),
            attr("request_id", "r-#{id}"),
            attr("cost_usd", "#{cost}")
          ]
        }
      end

    Geared.Ingest.ingest(
      "logs",
      %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]},
      team
    )
  end

  defp commit(session) do
    Geared.Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "#{session}-commit",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main b07bb86] x"}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-repo" => "git@github.com:acme/web.git"}
    )
  end

  defp row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#sessions-table tbody tr")
    |> Enum.flat_map(&LazyHTML.attribute(&1, "id"))
  end

  test "the list pages on the server with the total, and sorts through the URL", %{conn: conn} do
    sessions("web", for(i <- 1..53, do: {"s#{100 + i}", "ana@acme.com", i * 1.0}))

    {:ok, view, _html} = live(conn, ~p"/sessions")
    assert length(row_ids(view)) == 50
    assert has_element?(view, "#sessions-pager", "Showing 1 to 50 of 53")
    assert has_element?(view, "#sessions", "53 sessions")
    assert has_element?(view, "#sessions-table-export", "Export 53 rows as CSV")

    view |> element("#sessions-pager a", "2") |> render_click()
    assert_patch(view, ~p"/sessions?page=2")
    assert length(row_ids(view)) == 3
    assert has_element?(view, "#sessions-pager", "Showing 51 to 53 of 53")

    # A click on a header sorts by that column, from the first page.
    view |> element("#sort-cost") |> render_click()
    assert_patch(view, ~p"/sessions?dir=desc&sort=cost")
    assert hd(row_ids(view)) == "session-s153"

    {:ok, view, _html} = live(conn, ~p"/sessions?sort=cost&dir=asc&page=2")
    assert row_ids(view) == ["session-s151", "session-s152", "session-s153"]
  end

  test "the filters narrow the list, and each row links to its session and person", %{
    conn: conn
  } do
    sessions("web", [{"w1", "ana@acme.com", 1.0}, {"w2", "bo@acme.com", 2.0}])
    sessions("api", [{"a1", "cy@acme.com", 4.0}])
    commit("w1")
    Geared.AccountsFixtures.team_fixture("web")

    {:ok, view, _html} = live(conn, ~p"/sessions?range=7d")
    assert Enum.sort(row_ids(view)) == ["session-a1", "session-w1", "session-w2"]

    view |> element("#team-web") |> render_click()
    assert_patch(view, ~p"/sessions?range=7d&team=web")
    view |> form("#session-filters", %{"outcome" => "no_commit"}) |> render_change()
    assert_patch(view, ~p"/sessions?outcome=no_commit&range=7d&team=web")
    assert row_ids(view) == ["session-w2"]

    assert has_element?(view, ~s(#session-w2 a[href="/sessions/w2?range=7d"]))
    assert has_element?(view, ~s(#session-w2 a[href="/people/bo%40acme.com?range=7d"]))
    assert has_element?(view, ~s(#session-w2 a[href="/?range=7d&team=web"]))

    {:ok, view, _html} = live(conn, ~p"/sessions?outcome=commit")
    assert row_ids(view) == ["session-w1"]

    {:ok, view, _html} = live(conn, ~p"/sessions?person=cy@acme.com")
    assert row_ids(view) == ["session-a1"]
    assert has_element?(view, "#filters-chips", "cy@acme.com")
  end

  test "a member sees only their own sessions", %{conn: conn} do
    sessions("sessions-web", [{"w1", "mia@sessions.test", 1.0}, {"w2", "max@sessions.test", 2.0}])
    member = user_fixture(email: "mia@sessions.test", role: "member", teams: ["sessions-web"])
    conn = log_in_user(conn, member)

    {:ok, view, _html} = live(conn, ~p"/sessions")
    assert row_ids(view) == ["session-w1"]
    refute has_element?(view, "#filters-chips")

    assert {:error, {:live_redirect, %{to: "/"}}} =
             live(conn, ~p"/sessions?person=max@sessions.test")
  end
end
