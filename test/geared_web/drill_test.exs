defmodule GearedWeb.DrillTest do
  @moduledoc """
  A count on a page links to a list with the same rows, the filters show
  as chips, and the team filter takes several teams.
  """

  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One priced request for each `{session, email}`, in one payload of
  # `team`, `hours` before now.
  defp sessions(team, rows, hours \\ 1) do
    records =
      for {id, email} <- rows do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond) - hours * 3_600_000_000_000}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr("session.id", id),
            attr("user.email", email),
            attr("request_id", "r-#{id}"),
            attr("cost_usd", "1")
          ]
        }
      end

    Geared.Ingest.ingest(
      "logs",
      %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]},
      %{"team.name" => team}
    )
  end

  defp hook(session, command, stdout, repo \\ "git@github.com:acme/web.git") do
    Geared.Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "#{session}-#{System.unique_integer([:positive])}",
        "tool_input" => %{"command" => command},
        "tool_response" => %{"stdout" => stdout}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-repo" => repo}
    )
  end

  defp doc(view), do: view |> render() |> LazyHTML.from_fragment()

  # The count in the text and the link of the element of `selector`.
  defp count_link(view, selector) do
    node = view |> doc() |> LazyHTML.query(selector)
    [href] = LazyHTML.attribute(node, "href")
    [count] = Regex.run(~r/\d+/, LazyHTML.text(node))
    {String.to_integer(count), href}
  end

  # Claude Code events of one session, in one payload.
  defp claude_events(session, events) do
    records =
      for {name, attrs} <- events do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
          "body" => %{"stringValue" => name},
          "attributes" => [
            attr("session.id", session),
            attr("tool_use_id", "#{session}-#{System.unique_integer([:positive])}")
            | Enum.map(attrs, fn {k, v} -> attr(to_string(k), v) end)
          ]
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]
    })
  end

  # Each session of `sessions/2` costs $1, so the spend counts them.
  defp spend(view) do
    [usd] =
      Regex.run(~r/Spend was \$([\d.]+)/, view |> element("#answer-text") |> render(),
        capture: :all_but_first
      )

    String.to_float(usd)
  end

  defp session_rows(view),
    do: view |> doc() |> LazyHTML.query("#sessions-table tbody tr") |> Enum.count()

  test "the approvals by hand open their sessions, and the link counts sessions, not approvals",
       %{conn: conn} do
    approve =
      {"claude_code.tool_decision",
       [tool_name: "Bash", decision: "accept", source: "user_temporary"]}

    claude_events("p1", [approve, approve, approve])
    claude_events("p2", [approve])

    {:ok, view, _html} = live(conn, ~p"/permissions")
    assert has_element?(view, "#permission-table td", "4")

    {count, href} = count_link(view, "#permission-table td a")
    assert count == 2

    {:ok, list, _html} = live(conn, href)
    assert session_rows(list) == 2
  end

  test "the failed calls of a tool open their failures by kind with the same count",
       %{conn: conn} do
    fail = {"claude_code.tool_result", [tool_name: "Bash", success: "false"]}
    claude_events("f1", [fail, fail])
    claude_events("f2", [fail, {"claude_code.tool_result", [tool_name: "Bash", success: "true"]}])

    {:ok, view, _html} = live(conn, ~p"/toolset")
    assert has_element?(view, "#answer-text", "3 of 4 calls failed (75.0%)")
    refute has_element?(view, "#tool-errors")
    assert has_element?(view, "#failure-bars-Bash", "3 of 4 calls")
    refute conn |> live(~p"/spend") |> elem(1) |> has_element?("#tool-errors")

    [href] =
      view |> doc() |> LazyHTML.query("#failure-bars-Bash a") |> LazyHTML.attribute("href")

    assert href =~ "/tool-failures?"

    {:ok, kinds, _html} = live(conn, href)
    assert has_element?(kinds, "#tool-failures", "3 failures")
  end

  # Agent pull request `n` of acme/web: a session links it at `linked`,
  # and it merges at `merged` (nil: still open).
  defp linked_pr(n, linked, merged) do
    url = "https://github.com/acme/web/pull/#{n}"

    Geared.Ingest.hook(
      %{
        "session_id" => "p#{n}",
        "tool_use_id" => "t-p#{n}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "git@github.com:acme/web.git",
        "x-geared-time" => "#{DateTime.to_unix(linked, :millisecond)}"
      }
    )

    Geared.Fixtures.pull_request!(%{
      url: url,
      repo: "acme/web",
      number: n,
      state: if(merged, do: "merged", else: "open"),
      additions: 10,
      opened_at: DateTime.add(linked, -7200),
      merged_at: merged,
      synced_at: DateTime.utc_now(:second)
    })
  end

  test "the Delivered link of a past range lists the pull requests merged in it", %{conn: conn} do
    now = DateTime.utc_now(:second)
    day = 86_400
    # Linked before the range and merged inside: a delivery of the range.
    linked_pr(1, DateTime.add(now, -12 * day), DateTime.add(now, -6 * day))
    # Linked inside the range and merged after it: not a delivery of it.
    linked_pr(2, DateTime.add(now, -6 * day), DateTime.add(now, -day))

    from = Date.to_iso8601(Date.add(Date.utc_today(), -8))
    to = Date.to_iso8601(Date.add(Date.utc_today(), -3))

    {:ok, home, _html} = live(conn, ~p"/?from=#{from}&to=#{to}")
    assert has_element?(home, "#total-deliveries-value", "1")

    [href] =
      home |> doc() |> LazyHTML.query("#total-deliveries-link") |> LazyHTML.attribute("href")

    {:ok, table, _html} = live(conn, href)
    assert pull_request_rows(table) == 1
    assert has_element?(table, "#pull-requests", "acme/web#1")
    refute has_element?(table, "#pull-requests", "acme/web#2")
  end

  test "the Delivered count of the home page counts merged pull requests, without direct pushes",
       %{conn: conn} do
    now = DateTime.utc_now(:second)
    before_window = DateTime.add(now, -10 * 86_400)

    # Pull request 4 has its link before the 7 days, and merged inside
    # them: a delivery of the window, and a row of its drill.
    for {n, state, linked} <- [
          {1, "merged", now},
          {2, "merged", now},
          {3, "open", now},
          {4, "merged", before_window}
        ] do
      url = "https://github.com/acme/web/pull/#{n}"

      Geared.Ingest.hook(
        %{
          "session_id" => "p#{n}",
          "tool_use_id" => "t-p#{n}",
          "tool_input" => %{"command" => "gh pr create --fill"},
          "tool_response" => %{"stdout" => url}
        },
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-repo" => "git@github.com:acme/web.git",
          "x-geared-time" => "#{DateTime.to_unix(linked, :millisecond)}"
        }
      )

      Geared.Fixtures.pull_request!(%{
        url: url,
        repo: "acme/web",
        number: n,
        state: state,
        additions: 10,
        opened_at: DateTime.add(linked, -7200),
        merged_at: if(state == "merged", do: DateTime.add(now, -3600)),
        synced_at: now
      })
    end

    # A direct push is not a delivery.
    hook("d1", "git commit -m x", "[main a07bb86] x")

    Geared.Repo.insert!(%Geared.Outcomes.DirectDelivery{
      repo: "acme/web",
      sha: "a07bb86e93222e276ea5f7b40607a5ed925b2f96",
      session_id: "d1",
      committed_at: DateTime.add(now, -60),
      synced_at: now
    })

    {:ok, home, _html} = live(conn, ~p"/?range=7d")
    assert has_element?(home, "#total-deliveries-value", "3")

    # The link of Delivered on home opens the same 3 pull requests.
    [href] =
      home |> doc() |> LazyHTML.query("#total-deliveries-link") |> LazyHTML.attribute("href")

    assert href =~ "delivered=1"
    {:ok, table, _html} = live(conn, href)
    assert pull_request_rows(table) == 3
    assert has_element?(table, "#pull-request-filters-chips")
  end

  test "a team that stopped keeps the window of the org, says so, and shows no change",
       %{conn: conn} do
    team_fixture("web")
    team_fixture("api")
    day = 24
    # Both teams worked 20 days ago, so the window before has data. api
    # stops 6 days ago. Its session of 10 days ago is outside the 7 days.
    sessions("web", [{"w0", "wes@acme.com"}], 20 * day)
    sessions("api", [{"a0", "abe@acme.com"}], 20 * day)
    sessions("api", [{"a3", "abe@acme.com"}], 10 * day)
    sessions("api", [{"a1", "abe@acme.com"}, {"a2", "abe@acme.com"}], 6 * day)
    sessions("web", [{"w1", "wes@acme.com"}])

    # The row of api and the sessions that it opens have the same window.
    {:ok, spend, _} = live(conn, ~p"/spend?range=7d&split=team")
    render_async(spend, 5_000)
    assert has_element?(spend, "#spend-api", "$2.00")

    {:ok, list, _} = live(conn, ~p"/sessions?range=7d&team=api")
    assert has_element?(list, "#answer-text", "No data since")
    assert has_element?(list, "#answer-text", "2 sessions cost $2.00")

    # The view of api has no whole window, so no change shows. web has one.
    {:ok, api, _} = live(conn, ~p"/?range=7d&team=api")
    assert has_element?(api, "#answer-text", "No data since")
    assert has_element?(api, "#freshness", "The data of this view stops before the end")
    # The data covers the week before, so the chart keeps it.
    assert api |> doc() |> LazyHTML.query("#weeks-spend-chart circle[r='4']") |> Enum.count() == 2

    {:ok, web, _} = live(conn, ~p"/?range=7d&team=web")
    refute has_element?(web, "#answer-text", "No data since")
    refute has_element?(web, "#freshness", "so no change shows")
  end

  test "when the whole org stopped, the page says so and still compares the whole windows",
       %{conn: conn} do
    team_fixture("web")
    sessions("web", [{"w0", "wes@acme.com"}], 25 * 24)
    sessions("web", [{"w1", "wes@acme.com"}], 6 * 24)

    # The team is the whole org, so it has the same rule as the org.
    for path <- [~p"/?range=7d", ~p"/?range=7d&team=web"] do
      {:ok, home, _} = live(conn, path)
      assert has_element?(home, "#answer-text", "No data since")
      assert has_element?(home, "#freshness", "compared with the 7 days before")
    end
  end

  test "the waste page without a kind shows all parts of the waste", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/waste?range=7d")
    assert has_element?(view, "h1", "Spend that never reached main")
    assert has_element?(view, "#waste-sessions")
  end

  test "the chips show the filters, and each one or all of them go away", %{conn: conn} do
    sessions("web", [{"w1", "ana@acme.com"}])
    team_fixture("web")

    {:ok, view, _html} =
      live(conn, ~p"/sessions?range=7d&team=web&person=ana@acme.com&repo=acme/web")

    assert has_element?(view, "#chip-team-web")
    assert has_element?(view, "#filters-chips", "ana@acme.com")
    assert has_element?(view, "#filters-chips", "Repository")

    view |> element("#chip-repo-acme-web a") |> render_click()
    assert_patch(view, "/sessions?person=ana%40acme.com&range=7d&team=web")
    assert session_rows(view) == 1

    view |> element("#filters-clear") |> render_click()
    assert_patch(view, "/sessions?range=7d")
  end

  describe "several teams" do
    setup do
      sessions("web", [{"w1", "ana@acme.com"}, {"w2", "bo@acme.com"}])
      sessions("api", [{"a1", "cy@acme.com"}])
      team_fixture("web")
      :ok
    end

    test "two teams show the sum of both", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sessions?team=web,api")
      assert session_rows(view) == 3

      {:ok, view, _html} = live(conn, ~p"/spend?team=web")
      assert spend(view) == 2.0
      # A team pill adds its team to the filter.
      assert has_element?(view, ~s(#team-api[href*="team=web%2Capi"]))

      {:ok, view, _html} = live(conn, ~p"/spend?team=web,api")
      assert spend(view) == 3.0
      assert has_element?(view, "#chip-team-web")
      assert has_element?(view, "#chip-team-api")
    end

    test "a team without data shows a message, not zeros", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/spend?team=web,nope")
      assert has_element?(view, "#unknown-team", ~s("nope"))
      refute has_element?(view, "#answer")
      assert has_element?(view, ~s(#unknown-team a[href="/spend"]), "Show all teams")

      # New data does not load the page of a team without data.
      {:ok, view, _html} = live(conn, ~p"/delivery?team=nope")
      send(view.pid, {:ingested, %{}})
      assert has_element?(view, "#unknown-team")
    end

    test "a lead in one team picks any team", %{conn: conn} do
      conn = log_in_user(conn, user_fixture(role: "lead", teams: ["web"]))

      {:ok, view, _html} = live(conn, ~p"/spend")
      assert spend(view) == 3.0
      assert has_element?(view, "#team-api")

      {:ok, view, _html} = live(conn, ~p"/spend?team=api")
      assert spend(view) == 1.0
    end
  end
end
