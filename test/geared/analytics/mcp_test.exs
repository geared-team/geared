defmodule Geared.Analytics.McpTest do
  use Geared.DataCase, async: true

  alias Geared.Analytics.Mcp
  alias Geared.Ingest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session with a priced request and one tool result for
  # each call: `{server, tool, success, bytes}`, or `:unnamed` for a call
  # without OTEL_LOG_TOOL_DETAILS=1.
  defp session(id, team, email, at, calls) do
    common = [attr("session.id", id), attr("user.email", email)]

    results =
      for {call, i} <- Enum.with_index(calls) do
        extra =
          case call do
            :unnamed ->
              [attr("tool_name", "mcp_tool"), attr("success", "true")]

            {server, tool, success, bytes} ->
              [
                attr("tool_name", "mcp_tool"),
                attr("success", success),
                attr("tool_result_size_bytes", bytes),
                attr(
                  "tool_parameters",
                  Jason.encode!(%{"mcp_server_name" => server, "mcp_tool_name" => tool})
                )
              ]
          end

        %{
          "timeUnixNano" => nanos(DateTime.add(at, 10 + i)),
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" => common ++ [attr("tool_use_id", "#{id}-#{i}") | extra]
        }
      end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    common ++
                      [
                        attr("request_id", "r-#{id}"),
                        attr("model", "claude-sonnet-4-5"),
                        attr("cost_usd", 1.0)
                      ]
                }
                | results
              ]
            }
          ]
        }
      ]
    })
  end

  defp filters(teams \\ :all) do
    until = DateTime.utc_now()
    %{since: DateTime.add(until, -30 * 86_400), until: until, teams: teams}
  end

  test "parse reads the server and the tool of an MCP name" do
    assert Mcp.parse("mcp__github__get_issue") == {"github", "get_issue"}
    assert Mcp.parse("mcp__linear__issues__list") == {"linear", "issues__list"}
    assert Mcp.parse("mcp_tool") == :unnamed

    for name <- ["mcp__github", "mcp____x", "mcp__github__", "Bash", "mcp", nil] do
      assert Mcp.parse(name) == nil
    end
  end

  test "the report counts each server and tool, and the unnamed calls" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    session("m1", "web", "ana@acme.com", at, [
      {"github", "get_issue", true, 4_000},
      {"github", "get_issue", false, 0},
      {"github", "create_pr", true, 400},
      :unnamed
    ])

    session("m2", "api", "bo@acme.com", at, [{"github", "get_issue", true, 4_000}])
    session("m3", "api", "bo@acme.com", at, [{"grafana", "query", true, 40_000}])

    page = Mcp.page(filters())

    assert [github, grafana] = page.servers
    assert %{server: "github", calls: 4, failures: 1, sessions: 2, people: 2, tools: 2} = github
    assert %{server: "grafana", calls: 1, sessions: 1, people: 1, tools: 1} = grafana

    assert [get_issue, create_pr, query] = page.tools
    assert %{name: "mcp__github__get_issue", calls: 3, failures: 1, sessions: 2} = get_issue
    assert %{tool: "create_pr", calls: 1} = create_pr
    assert %{server: "grafana", tool: "query"} = query

    # The tools of a server add up to the server.
    for key <- [:calls, :failures] do
      assert Enum.sum_by(Enum.filter(page.tools, &(&1.server == "github")), &Map.get(&1, key)) ==
               Map.get(github, key)
    end

    assert %{calls: 1, sessions: 1} = page.unnamed

    # 8,000 bytes of results are 2,000 tokens at 4 bytes for each token.
    assert get_issue.tokens == div(8_000, Geared.Analytics.Context.bytes_per_token())
    assert get_issue.cost > 0
    assert Enum.sum(get_issue.trend) == 3
    assert length(get_issue.trend) == 30

    assert Mcp.page(filters(["api"])).servers |> Enum.map(&{&1.server, &1.calls}) ==
             [{"github", 1}, {"grafana", 1}]

    assert Enum.sort(Mcp.session_ids(filters(), "github")) == ["m1", "m2"]
    assert Geared.Analytics.tool_sessions(filters(), "mcp__github__create_pr") == ["m1"]
  end

  test "a window longer than a month has weekly buckets, and a long window has fewer bars" do
    until = DateTime.utc_now()
    window = &%{since: DateTime.add(until, -&1), until: until}

    assert Mcp.buckets(window.(3600)) == {1, 1}
    assert Mcp.buckets(window.(31 * 86_400)) == {1, 31}
    assert Mcp.buckets(window.(90 * 86_400)) == {7, 13}
    assert Mcp.buckets(window.(182 * 86_400)) == {7, 26}
    assert Mcp.buckets(window.(3 * 365 * 86_400)) == {49, 23}
  end
end
