defmodule Geared.Analytics.PracticesTest do
  use Geared.DataCase, async: true

  alias Geared.Ingest
  alias Geared.Analytics.Practices

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One interactive session of `email` for `team`: a prompt `hours_ago`
  # hours before now, a model request a minute later and one call of
  # each tool in `tools`.
  defp session(email, team, id, hours_ago, tools) do
    at = DateTime.add(DateTime.utc_now(), -hours_ago * 3600)

    record = fn name, offset, extra ->
      %{
        "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, offset), :nanosecond)}",
        "body" => %{"stringValue" => "claude_code.#{name}"},
        "attributes" => [attr("session.id", id), attr("user.email", email)] ++ extra
      }
    end

    records =
      [
        record.("user_prompt", 0, [attr("prompt_length", "40")]),
        record.("api_request", 60, [attr("request_id", "r-#{id}"), attr("cost_usd", "1.0")])
      ] ++
        for {tool, i} <- Enum.with_index(tools) do
          record.("tool_result", 30 + i, [
            attr("tool_name", tool),
            attr("success", "true"),
            attr("tool_use_id", "#{id}-#{i}")
          ])
        end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  @mcp "mcp__github__create_issue"

  test "the share of a person sits next to the median of the team, and a missing signal is not 0" do
    # Ana: 4 sessions with tool calls, one with an MCP tool. a1 and a2 run
    # at the same time.
    session("ana@acme.dev", "web", "a1", 2, [@mcp])
    session("ana@acme.dev", "web", "a2", 2, ["Read"])
    session("ana@acme.dev", "web", "a3", 30, ["Read"])
    session("ana@acme.dev", "web", "a4", 60, ["Skill"])
    # Bob: MCP in both sessions.
    session("bob@acme.dev", "web", "b1", 5, [@mcp])
    session("bob@acme.dev", "web", "b2", 50, [@mcp])
    # Cat: one session with a tool call, and one without any.
    session("cat@acme.dev", "web", "c1", 6, ["Read"])
    session("cat@acme.dev", "web", "c2", 70, [])
    # Dan sends no tool calls, so the MCP signal is not collected for him.
    session("dan@acme.dev", "web", "d1", 7, [])
    # Another team does not count.
    session("oz@acme.dev", "ops", "o1", 8, [@mcp])

    now = DateTime.utc_now()

    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      agent: nil,
      person: "ana@acme.dev"
    }

    result = Practices.compare(filters, "ana@acme.dev", "web")
    rows = Map.new(result.rows, &{&1.key, &1})

    assert {result.sessions, result.people} == {4, 4}
    # Shares of MCP: ana 1/4, bob 2/2, cat 0/1, dan not collected.
    assert %{share: 0.25, known: 4, median: 0.25, people: 3} = rows["mcp"]
    assert %{share: 0.25, median: +0.0, people: 3} = rows["skill"]
    # No turn has a permission mode: plan mode is not collected for anyone.
    assert %{share: nil, known: 0, median: nil, people: 0} = rows["plan"]
    assert %{share: 0.5, known: 4} = rows["parallel"]

    # Dan has no share, and the team median stays.
    dan = Practices.compare(%{filters | person: "dan@acme.dev"}, "dan@acme.dev", "web")
    assert %{share: nil, known: 0, median: 0.25} = Enum.find(dan.rows, &(&1.key == "mcp"))
  end

  test "the median of an even count is the mean of the middle two" do
    assert Practices.median([0.1, 0.4, 0.2, 0.3]) == 0.25
    assert Practices.median([]) == nil
  end
end
