defmodule GearedWeb.DrillTest do
  @moduledoc """
  A count on a page links to a list with the same rows, the filters show
  as chips, and the team filter takes several teams.
  """

  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One priced request for each `{session, email}`, in one payload of `team`.
  defp sessions(team, rows) do
    records =
      for {id, email} <- rows do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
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
      team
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

  defp pull_request_rows(view),
    do: view |> doc() |> LazyHTML.query("#pull-request-table tbody tr") |> Enum.count()

  test "the sessions of a configuration open as a list with the same sessions", %{conn: conn} do
    start = fn session, hash ->
      Geared.Ingest.hook(
        %{
          "session_id" => session,
          "hook_event_name" => "SessionStart",
          "geared_config" => %{"CLAUDE.md" => hash}
        },
        %{"x-geared-agent" => "claude_code"}
      )
    end

    start.("c1", "0123456789abcdef")
    start.("c2", "0123456789abcdef")
    start.("c3", "fedcba9876543210")

    {:ok, view, _html} = live(conn, ~p"/configs?range=7d")

    links =
      for row <- view |> doc() |> LazyHTML.query("#configs tbody tr") do
        [id] = LazyHTML.attribute(row, "id")
        count_link(view, "##{id}-sessions")
      end

    assert links |> Enum.map(&elem(&1, 0)) |> Enum.sort() == [1, 2]

    for {count, href} <- links do
      assert URI.decode_query(URI.parse(href).query)["range"] == "7d"
      {:ok, list, _html} = live(conn, href)
      assert session_rows(list) == count
      assert has_element?(list, "#filters-chips", "Configuration")
    end
  end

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

    {:ok, view, _html} = live(conn, ~p"/spend")
    assert has_element?(view, "#tool-errors dd", "3 / 4")

    [href] = view |> doc() |> LazyHTML.query("#tool-errors dt a") |> LazyHTML.attribute("href")
    assert href =~ "/tool-failures?"

    {:ok, kinds, _html} = live(conn, href)
    assert has_element?(kinds, "#tool-failures", "3 failures")
  end

  test "the sessions of a repository open as a list with the same sessions", %{conn: conn} do
    hook("r1", "git commit -m a", "[main a1b2c3d] a")
    hook("r2", "git commit -m b", "[main b2c3d4e] b")
    hook("r3", "git commit -m c", "[main c3d4e5f] c", "git@github.com:acme/api.git")

    {:ok, view, _html} = live(conn, ~p"/delivery")
    {count, href} = count_link(view, "#repo-acme-web a")
    assert count == 2

    {:ok, list, _html} = live(conn, href)
    assert session_rows(list) == 2
    refute has_element?(list, "#session-r3")
  end

  test "the escaped and the merged pull requests of the Slip flow open in the table", %{
    conn: conn
  } do
    now = DateTime.utc_now(:second)

    for {n, state, reverted} <- [{1, "merged", true}, {2, "merged", false}, {3, "open", false}] do
      url = "https://github.com/acme/web/pull/#{n}"
      hook("p#{n}", "gh pr create --fill", url)

      Geared.Fixtures.pull_request!(%{
        url: url,
        repo: "acme/web",
        number: n,
        state: state,
        additions: 10,
        opened_at: DateTime.add(now, -7200),
        merged_at: if(state == "merged", do: DateTime.add(now, -3600)),
        reverted_at: if(reverted, do: DateTime.add(now, -600)),
        synced_at: now
      })
    end

    {:ok, view, _html} = live(conn, ~p"/outcomes")

    for {selector, expected} <- [{"#slip-escaped-link", 1}, {"#slip-merged-link", 2}] do
      {count, href} = count_link(view, selector)
      assert count == expected
      assert URI.parse(href).fragment == "pull-requests"

      {:ok, table, _html} = live(conn, href)
      assert pull_request_rows(table) == expected
      assert has_element?(table, "#pull-request-filters-chips")
    end

    # A node of the Sankey has the same link rule.
    assert has_element?(view, ~s(#slip-sankey-count a[href*="slip=reverted"]))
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
      {:ok, view, _html} = live(conn, ~p"/outcomes?team=nope")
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
