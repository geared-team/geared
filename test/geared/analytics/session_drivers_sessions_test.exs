defmodule Geared.Analytics.SessionDriversSessionsTest do
  use Geared.DataCase, async: true

  @moduletag :pull_requests

  alias Geared.Ingest
  alias Geared.Analytics.{SessionDrivers, Timing}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  # One interactive Claude Code session of `email`: a prompt `hours_ago`
  # hours before now, a model request `seconds` later and one call of each
  # tool in `tools`. A tool "Skill:name" is a Skill tool call of the skill.
  defp session(id, email, hours_ago, tools, seconds \\ 600) do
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
        record.("api_request", seconds, [attr("request_id", "r-#{id}"), attr("cost_usd", "2.0")])
      ] ++
        for {tool, i} <- Enum.with_index(tools) do
          skill =
            case tool do
              "Skill:" <> name ->
                [attr("tool_parameters", Jason.encode!(%{"skill_name" => name}))]

              _ ->
                []
            end

          record.(
            "tool_result",
            30 + i,
            [
              attr("tool_name", hd(String.split(tool, ":"))),
              attr("success", "true"),
              attr("tool_use_id", "#{id}-#{i}")
            ] ++ skill
          )
        end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  # A hook prompt with the permission mode and the own length of the turn.
  defp hook_prompt(id, hours_ago, mode, own_length) do
    at = DateTime.add(DateTime.utc_now(), -hours_ago * 3600)

    Ingest.hook(
      %{
        "session_id" => id,
        "hook_event_name" => "UserPromptSubmit",
        "prompt_id" => "#{id}-p",
        "prompt_origin" => "human",
        "permission_mode" => mode,
        "own_length" => own_length
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  defp merged(session, number) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "pr_urls" => ["https://github.com/acme/web/pull/#{number}"]
      },
      %{"x-geared-agent" => "claude_code"}
    )

    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/web/pull/#{number}",
      repo: "acme/web",
      number: number,
      state: "merged",
      opened_at: DateTime.add(now, -86_400),
      merged_at: DateTime.add(now, -3600),
      closed_at: DateTime.add(now, -3600),
      synced_at: now
    })
  end

  defp filters do
    now = DateTime.utc_now()
    %{since: DateTime.add(now, -7 * 86_400), until: now, teams: :all, person: nil, agent: nil}
  end

  test "table/2: each skill that a session ran is a comparison of the sessions that ran it" do
    session("k1", "ana@acme.dev", 3, ["Skill:review", "Edit"])
    session("k2", "bo@acme.dev", 4, ["Skill:review", "Skill:deploy", "Edit"])
    session("k3", "cy@acme.dev", 5, ["Edit"])
    # k4 has no tool call, so it has no signal of a skill.
    session("k4", "di@acme.dev", 6, [])
    merged("k1", 1)

    rows = SessionDrivers.table(filters())
    review = Enum.find(rows, &(&1.key == "skill-review"))
    deploy = Enum.find(rows, &(&1.key == "skill-deploy"))

    # review has the most sessions, so it comes first of the skills.
    assert Enum.find_index(rows, &(&1 == review)) < Enum.find_index(rows, &(&1 == deploy))
    assert %{kind: :skill, label: "review", known: 3} = review
    assert %{with: %{sessions: 2, deliveries: 1}, without: %{sessions: 1}} = review
    assert %{known: 3, with: %{sessions: 1}, without: %{sessions: 2}} = deploy
    assert {:sessions, _, _} = review.gate
  end

  defp mcp_list(id, hours_ago, servers) do
    at = DateTime.add(DateTime.utc_now(), -hours_ago * 3600)

    Ingest.hook(
      %{
        "session_id" => id,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "mcp_servers" => Enum.map(servers, &%{"name" => &1, "scope" => "user"})
        }
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  test "table/2: an MCP server compares the sessions that used it with the sessions that have it and did not" do
    # m1 has github and calls it. m2 has github and does not. m3 calls
    # sentry and has no list, so it is on no side of github.
    session("m1", "ana@acme.dev", 3, ["mcp__github__get_issue", "Edit"])
    mcp_list("m1", 3, ["github"])
    session("m2", "bo@acme.dev", 4, ["Edit"])
    mcp_list("m2", 4, ["github", "sentry"])
    session("m3", "cy@acme.dev", 5, ["mcp__sentry__issues", "Edit"])

    rows = Map.new(SessionDrivers.table(filters()), &{&1.key, &1})

    assert %{kind: :mcp, label: "github", known: 2} = rows["mcp-github"]
    assert %{with: %{sessions: 1}, without: %{sessions: 1}} = rows["mcp-github"]
    # m3 used sentry, m2 has it and did not use it.
    assert %{known: 2, with: %{sessions: 1}, without: %{sessions: 1}} = rows["mcp-sentry"]
  end

  test "sessions/1: the MCP tools of a Codex exec call are uses, and its context sizes are its list" do
    session("x1", "ana@acme.dev", 3, ["Edit"])
    at = "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3 * 3600 + 60))}"
    codex = %{"x-geared-agent" => "codex", "x-geared-time" => at}

    Ingest.hook(
      %{
        "session_id" => "x1",
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "call_1",
        "tool_name" => "exec",
        "tool_result_bytes" => 6,
        "mcp_tools" => %{"mcp__docs__search" => 2}
      },
      codex
    )

    server = fn name ->
      %{
        "name" => name,
        "listed_tools" => 0,
        "loaded_tools" => 0,
        "listed_bytes" => 40,
        "loaded_bytes" => 0,
        "deferred" => true
      }
    end

    Ingest.hook(
      %{
        "session_id" => "x1",
        "hook_event_name" => "Stop",
        "geared_context" => %{
          "mcp_servers" => [server.("docs"), server.("plain")],
          "skills" => []
        }
      },
      codex
    )

    assert [%{mcp: used, mcp_configured: listed}] = SessionDrivers.sessions(filters())
    assert used == MapSet.new(["docs"])
    assert listed == MapSet.new(["docs", "plain"])
  end

  test "sessions/1: the work type, the signals, the deliveries and the human time of each session" do
    # a1 and a2 of ana run at the same time. a1 edits a file and merges a
    # pull request. a3 only reads, alone, a day later.
    session("a1", "ana@acme.dev", 3, ["Edit", "Skill"])
    session("a2", "ana@acme.dev", 3, ["Read"], 300)
    session("a3", "ana@acme.dev", 27, ["Read"])
    merged("a1", 1)
    hook_prompt("a1", 3, "plan", "100-499")
    hook_prompt("a3", 27, "default", "20-99")

    now = DateTime.utc_now()

    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      person: nil,
      agent: nil
    }

    rows = Map.new(SessionDrivers.sessions(filters), &{&1.root, &1})

    assert %{type: "code", deliveries: 1, delivered: 1, cost: 2.0} = rows["a1"]
    assert %{type: "reading", deliveries: 0, delivered: 0} = rows["a2"]
    assert %{skill: true, parallel: true} = rows["a1"].signals
    assert %{skill: false, parallel: true} = rows["a2"].signals
    assert %{parallel: false} = rows["a3"].signals
    # The prompt length is the index of its bucket: 100-499 is the medium
    # band, 20-99 the short band. a2 sends no permission mode, so plan
    # mode is not known for it.
    assert %{plan: true, prompt_length: 3} = rows["a1"].signals
    assert %{plan: false, prompt_length: 2} = rows["a3"].signals
    refute Map.has_key?(rows["a2"].signals, :plan)

    # While a1 and a2 run, each one gets half of the time. So the sessions
    # add up to the human time of ana.
    human = Timing.human_seconds(filters).people["ana@acme.dev"]
    assert human > 0
    assert_in_delta Enum.sum_by(Map.values(rows), & &1.hours) * 3600, human, 1.0e-6
    assert rows["a2"].hours < rows["a3"].hours / 2 + 1.0e-9
  end
end
