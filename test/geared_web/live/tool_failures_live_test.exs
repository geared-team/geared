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

    {:ok, view, _html} = live(conn, ~p"/toolset")

    {:ok, view, _html} =
      view
      |> element(~s(#failure-bars-Bash a[href^="/tool-failures"]))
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

  test "the answer names the most common error kind with a name, not a missing type" do
    range = GearedWeb.DateRange.parse(%{"range" => "30d"}, "30d")
    rows = [%{kind: "No error type", failures: 8}, %{kind: "Shell", failures: 2}]
    top = GearedWeb.ToolFailuresLive.top_kind(rows)

    assert GearedWeb.ToolFailuresLive.answer([], 10, top, range) =~
             "The most common error kind is Shell, with 2 (20%)."

    none = GearedWeb.ToolFailuresLive.top_kind([%{kind: "No error type", failures: 10}])

    assert GearedWeb.ToolFailuresLive.answer([], 10, none, range) =~
             "None of them has an error type."
  end
end
