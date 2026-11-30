defmodule Geared.Analytics.ToolFailuresTest do
  # Rollups.run/0 and Rollups.backfill/0 take one advisory lock for all
  # sandboxes, so the modules that call them run one at a time.
  use Geared.DataCase, async: true, group: :rollup_lock

  alias Geared.{Analytics, Ingest}
  alias Geared.Analytics.ToolFailures

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # A tool result of `session`, from `team` and `email`.
  defp result(name, session, team, at, attrs) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => name},
                  "attributes" => [
                    attr("session.id", session) | Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp failure(session, team, email, tool, error_type, at) do
    attrs = [{"user.email", email}, {"tool_name", tool}, {"success", "false"}]
    attrs = if error_type, do: [{"error_type", error_type} | attrs], else: attrs
    result("claude_code.tool_result", session, team, at, attrs)
  end

  defp filters(teams \\ :all) do
    until = DateTime.utc_now()
    %{since: DateTime.add(until, -30 * 86_400), until: until, teams: teams}
  end

  test "an error type in other spellings is one kind" do
    for {type, kind} <- [
          {"ShellError", "Shell"},
          {"shell_error", "Shell"},
          {"Shell error", "Shell"},
          {"Error:ENOENT", "ENOENT"},
          {"Error: ENOENT", "ENOENT"},
          {"ENOENT: no such file", "ENOENT"},
          {"InputValidationError", "Input validation"},
          {"MCPError", "MCP"},
          {"McpError -32603", "Mcp"},
          {"E2BIG", "E2BIG"},
          {"timeout after 30000ms", "Timeout after"},
          {"Error", "Error"},
          {"", "No error type"},
          {"-1", "No error type"},
          {nil, "No error type"}
        ] do
      assert ToolFailures.error_kind(type) == kind,
             "#{inspect(type)} gave #{ToolFailures.error_kind(type)}"
    end
  end

  test "the kinds of a tool add up to its failure count, with teams and subagent threads" do
    at = DateTime.add(DateTime.utc_now(), -86_400)

    failure("s1", "web", "ana@acme.com", "Bash", "ShellError", at)
    failure("s1", "web", "ana@acme.com", "Bash", "shell_error", DateTime.add(at, 1))
    failure("s2", "web", "bo@acme.com", "Bash", nil, at)
    failure("s3", "api", "cy@acme.com", "Bash", "ShellError", at)
    failure("s3", "api", "cy@acme.com", "Read", "Error:ENOENT", at)

    # A Codex thread of the main session c-root fails an MCP call.
    result("codex.tool_result", "c-root", "api", at, [
      {"user.email", "cy@acme.com"},
      {"tool_name", "exec_command"},
      {"success", "true"}
    ])

    result("codex.tool_result", "c-sub", "api", DateTime.add(at, 5), [
      {"user.email", "cy@acme.com"},
      {"tool_name", "get_issue"},
      {"mcp_server", "github"},
      {"success", "false"}
    ])

    Ingest.hook(
      %{"session_id" => "c-root", "hook_event_name" => "SubagentStart", "agent_id" => "c-sub"},
      %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )

    failures = fn f, tool ->
      f |> Analytics.tool_results() |> Enum.find(%{failures: 0}, &(&1.tool == tool))
    end

    for f <- [filters(), filters(["web"]), filters(["api"])], tool <- ["Bash", "Read"] do
      %{rows: rows, total: total} = ToolFailures.kinds(f, tool: tool)
      assert total == failures.(f, tool).failures
      assert Enum.sum_by(rows, & &1.failures) == total
    end

    assert %{rows: [shell, none], total: 4} = ToolFailures.kinds(filters(), tool: "Bash")
    assert %{kind: "Shell", failures: 3, sessions: 2, people: 2} = shell
    assert %{kind: "No error type", failures: 1, sessions: 1} = none

    assert %{rows: [%{kind: "Shell", failures: 1}]} =
             ToolFailures.kinds(filters(["api"]), tool: "Bash")

    assert %{rows: [%{kind: "No error type", failures: 1, sessions: 1}], total: 1} =
             ToolFailures.kinds(filters(["api"]), mcp_server: "github")

    assert ToolFailures.session_ids(filters(), [mcp_server: "github"], "No error type") ==
             ["c-root"]

    assert Enum.sort(ToolFailures.session_ids(filters(), [tool: "Bash"], "Shell")) == ["s1", "s3"]
    assert ToolFailures.session_ids(filters(), [], "ENOENT") == ["s3"]
  end

  test "failures past the raw rows are not recorded, so the kinds still add up" do
    at = DateTime.add(DateTime.utc_now(), -86_400)
    failure("s1", "web", "ana@acme.com", "Bash", "ShellError", at)
    failure("s1", "web", "ana@acme.com", "Bash", "ShellError", DateTime.add(at, 1))
    Geared.Rollups.run()

    # Retention deletes the raw rows and keeps the rollup rows.
    Geared.Repo.query!("DELETE FROM events WHERE kind = 'tool_result' AND time = $1", [at])

    assert %{
             rows: [%{kind: "Shell", failures: 1}, %{kind: "Not recorded", failures: 1}],
             total: 2
           } =
             ToolFailures.kinds(filters(), tool: "Bash")
  end
end
