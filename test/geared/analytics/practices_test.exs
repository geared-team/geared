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

  # A prompt through the Geared hook, with the permission mode of the turn.
  defp hook_prompt(id, hours_ago, mode) do
    at = DateTime.add(DateTime.utc_now(), -hours_ago * 3600)

    Ingest.hook(
      %{
        "session_id" => id,
        "hook_event_name" => "UserPromptSubmit",
        "prompt_id" => "#{id}-p",
        "prompt_origin" => "human",
        "prompt_length" => 40,
        "permission_mode" => mode
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  # A model request of a subagent thread in session `id`.
  defp subagent(id, hours_ago) do
    at = DateTime.add(DateTime.utc_now(), -hours_ago * 3600 + 120)

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", id),
                    attr("request_id", "r-#{id}-sub"),
                    attr("agent_id", "sub-#{id}"),
                    attr("cost_usd", "0.5")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  @mcp "mcp__github__create_issue"

  test "the share of a person sits next to the median of the team or of everyone, and a missing signal is not 0" do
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
    # Ana sends the permission mode in a3 (plan) and a4 (default), and runs
    # a subagent in a2.
    hook_prompt("a3", 30, "plan")
    hook_prompt("a4", 60, "default")
    subagent("a2", 2)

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
    # Only Ana sends a permission mode: plan mode in 1 of 2 sessions.
    assert %{share: 0.5, known: 2, median: 0.5, people: 1} = rows["plan"]
    # Subagents: ana 1/4, bob, cat and dan 0.
    assert %{share: 0.25, known: 4, median: +0.0, people: 4} = rows["subagents"]
    assert %{share: 0.5, known: 4} = rows["parallel"]

    # Dan has no share, and the team median stays.
    dan = Practices.compare(%{filters | person: "dan@acme.dev"}, "dan@acme.dev", "web")
    assert %{share: nil, known: 0, median: 0.25} = Enum.find(dan.rows, &(&1.key == "mcp"))
    assert %{share: nil, known: 0, median: 0.5} = Enum.find(dan.rows, &(&1.key == "plan"))

    # Without a team, the median is over everyone: Oz of ops counts too.
    everyone = Practices.compare(filters, "ana@acme.dev", nil)
    assert everyone.people == 5
    assert %{share: 0.25, median: 0.625, people: 4} = Enum.find(everyone.rows, &(&1.key == "mcp"))
  end

  test "the median of an even count is the mean of the middle two" do
    assert Practices.median([0.1, 0.4, 0.2, 0.3]) == 0.25
    assert Practices.median([]) == nil
  end
end
