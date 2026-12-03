defmodule Geared.Analytics.SubagentsTest do
  use Geared.DataCase, async: true

  alias Geared.Analytics.Subagents
  alias Geared.Ingest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  # Priced Claude Code requests of one session: `{source, cost}` for each,
  # where the source is nil for the main thread or a query source such as
  # `agent:builtin:Explore`, and `{agent_id, cost}` sets `agent_id` too.
  defp requests(id, email, at, requests) do
    records =
      for {{source, cost}, i} <- Enum.with_index(requests) do
        thread =
          case source do
            nil -> []
            {agent_id, query} -> [attr("agent_id", agent_id), attr("query_source", query)]
            query -> [attr("query_source", query)]
          end

        %{
          "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, i), :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" =>
            [
              attr("session.id", id),
              attr("user.email", email),
              attr("request_id", "#{id}-#{i}"),
              attr("model", "claude-sonnet-5-5"),
              attr("cost_usd", cost),
              attr("input_tokens", 100),
              attr("cache_read_tokens", 300)
            ] ++ thread
        }
      end

    Ingest.ingest("logs", %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]})
  end

  defp start(id, at, agent_id, type) do
    Ingest.hook(
      %{
        "session_id" => id,
        "hook_event_name" => "SubagentStart",
        "agent_id" => agent_id,
        "agent_type" => type
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  test "rows by type with the share of session spend and the cost per run of hooked sessions" do
    at = DateTime.add(DateTime.utc_now(), -3600)

    # a1 starts two Explore runs and sends the hook. a2 has no hook, so its
    # spend stays out of the cost per run.
    requests("a1", "ana@acme.com", at, [
      {nil, 2.0},
      {{"x1", "agent:builtin:Explore"}, 1.0},
      {{"x2", "agent:builtin:Explore"}, 1.0}
    ])

    start("a1", at, "x1", "Explore")
    start("a1", at, "x2", "Explore")
    requests("a2", "bo@acme.com", at, [{"agent:builtin:Explore", 1.0}])
    requests("a3", "bo@acme.com", at, [{nil, 1.5}, {"agent:custom", 0.5}])

    until = DateTime.utc_now()
    rows = Subagents.rows(%{since: DateTime.add(until, -7200), until: until, teams: :all})
    by_type = Map.new(rows, &{&1.agent_type, &1})

    explore = by_type["Explore"]
    assert %{sessions: 2, people: 2, requests: 3, runs: 2} = explore
    assert_in_delta explore.cost, 3.0, 1.0e-9
    # 3.0 of the whole spend of a1 (4.0) and a2 (1.0).
    assert_in_delta explore.share, 0.6, 1.0e-9
    # Only the 2.0 of a1, which sent the hook, over its 2 runs.
    assert_in_delta explore.per_run, 1.0, 1.0e-9
    assert_in_delta explore.cache_read, 0.75, 1.0e-9

    assert %{runs: 0, per_run: nil, sessions: 1} = by_type["custom"]
    assert_in_delta by_type["custom"].share, 0.25, 1.0e-9

    assert Enum.map(rows, & &1.agent_type) == ["Explore", "custom"]
  end

  test "a run takes the type of the requests of its subagent, so a custom agent has one row" do
    at = DateTime.add(DateTime.utc_now(), -3600)

    # A request without `agent.name` has only "custom" for a custom agent.
    # The hook sends its real name.
    requests("c1", "ana@acme.com", at, [{nil, 1.0}, {{"x9", "agent:custom"}, 2.0}])
    start("c1", at, "x9", "code-reviewer")

    until = DateTime.utc_now()

    assert [%{agent_type: "custom", runs: 1, per_run: per_run}] =
             Subagents.rows(%{since: DateTime.add(until, -7200), until: until, teams: :all})

    assert_in_delta per_run, 2.0, 1.0e-9
  end
end
