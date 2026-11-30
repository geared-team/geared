defmodule GearedWeb.ToolFailuresLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  # Tool results of one session: `{tool, success, error_type}` for each
  # call. An MCP tool comes as Claude Code sends it with
  # OTEL_LOG_TOOL_DETAILS=1.
  defp session(id, team, email, calls) do
    at = DateTime.add(DateTime.utc_now(), -3600)

    records =
      for {{tool, success, error_type}, i} <- Enum.with_index(calls) do
        name =
          case Geared.Analytics.Mcp.parse(tool) do
            {server, name} ->
              [
                attr("tool_name", "mcp_tool"),
                attr(
                  "tool_parameters",
                  Jason.encode!(%{"mcp_server_name" => server, "mcp_tool_name" => name})
                )
              ]

            _ ->
              [attr("tool_name", tool)]
          end

        error = if error_type, do: [attr("error_type", error_type)], else: []

        %{
          "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, i), :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" =>
            [
              attr("session.id", id),
              attr("user.email", email),
              attr("tool_use_id", "#{id}-#{i}"),
              attr("success", success)
            ] ++ name ++ error
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  defp session_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#sessions-table tbody tr")
    |> LazyHTML.attribute("id")
    |> Enum.sort()
  end

  test "a failure count opens its error kinds, and a kind opens its sessions", %{conn: conn} do
    session("s1", "web", "ana@acme.com", [
      {"Bash", false, "ShellError"},
      {"Bash", false, "shell_error"},
      {"Bash", true, nil}
    ])

    session("s2", "web", "bo@acme.com", [{"Bash", false, nil}, {"Read", false, "ShellError"}])
    session("s3", "web", "cy@acme.com", [{"Bash", true, nil}])

    {:ok, view, _html} = live(conn, ~p"/spend")

    {:ok, view, _html} =
      view
      |> element(~s(#tool-errors a[href^="/tool-failures"]), "Bash")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(view, "#chip-tool-Bash")
    assert has_element?(view, "#tool-failures", "3 failures")
    assert has_element?(view, "#kind-Shell td", "Shell")
    assert has_element?(view, "#kind-No-error-type")

    {:ok, sessions, _html} =
      view
      |> element("#kind-Shell a")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(sessions, "#chip-error_kind-Shell")
    # s2 failed with a ShellError only in Read, so the Bash kind leaves it out.
    assert session_ids(sessions) == ["session-s1"]

    {:ok, sessions, _html} = live(conn, ~p"/sessions?error_kind=Shell")
    assert session_ids(sessions) == ["session-s1", "session-s2"]
  end

  test "the MCP report without MCP calls names the missing tool details", %{conn: conn} do
    session("e1", "web", "ana@acme.com", [{"Bash", true, nil}])

    {:ok, view, _html} = live(conn, ~p"/mcp?range=all")
    assert has_element?(view, "#mcp-servers", "No MCP call with a server name")
    assert has_element?(view, "#mcp-gap")
  end

  test "the MCP report links each count to its rows", %{conn: conn} do
    session("m1", "web", "ana@acme.com", [
      {"mcp__github__get_issue", true, nil},
      {"mcp__github__get_issue", false, "McpError"},
      {"mcp__github__create_pr", true, nil},
      {"mcp_tool", true, nil}
    ])

    session("m2", "web", "bo@acme.com", [{"mcp__grafana__query", true, nil}])

    {:ok, view, _html} = live(conn, ~p"/mcp")

    assert has_element?(view, "#mcp-unnamed", "1 MCP call in 1 session has no server name")

    assert has_element?(
             view,
             "#mcp-servers-table-github-low-confidence",
             "Low confidence: 3 calls"
           )

    {:ok, failures, _html} =
      view
      |> element("#mcp-servers-table-github-failures")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(failures, "#chip-mcp_server-github")
    assert has_element?(failures, "#kind-Mcp", "Mcp")

    {:ok, view, _html} = live(conn, ~p"/mcp")

    {:ok, sessions, _html} =
      view
      |> element("#mcp-tools-table-mcp__grafana__query-calls")
      |> render_click()
      |> follow_redirect(conn)

    assert session_ids(sessions) == ["session-m2"]

    conn = get(conn, ~p"/export/mcp-tools")
    [header | rows] = conn |> response(200) |> String.split("\r\n", trim: true)
    assert header =~ "Tool,Server,Tool calls,Failures"
    assert length(rows) == 3
  end
end
