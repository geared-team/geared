defmodule Geared.Analytics.ContextTest do
  use Geared.DataCase, async: true

  alias Geared.{Analytics, Ingest}

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  defp log(name, session, at, attrs) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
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

  defp hook(agent, session, body, at) do
    Ingest.hook(Map.merge(%{"session_id" => session}, body), %{
      "x-geared-agent" => agent,
      "x-geared-time" => "#{DateTime.to_unix(at)}"
    })
  end

  setup do
    t0 = DateTime.add(DateTime.utc_now(), -5 * 3600) |> DateTime.truncate(:second)

    %{
      t0: t0,
      filters: %{since: DateTime.add(t0, -60), until: DateTime.utc_now(), teams: :all, agent: nil}
    }
  end

  test "splits the reported cost by token type in proportion to list prices", %{
    t0: t0,
    filters: f
  } do
    # claude-sonnet-5-5: $2 input, $0.10 cache read, $10 output, $2.50 cache
    # write per million tokens. At list prices this request costs $0.0035.
    log("claude_code.api_request", "s1", t0,
      request_id: "r1",
      model: "claude-sonnet-5-5",
      input_tokens: 0,
      output_tokens: 100,
      cache_read_tokens: 25_000,
      cache_creation_tokens: 0,
      cost_usd: 0.007
    )

    # A model without a list price keeps its reported cost as unpriced.
    log("claude_code.api_request", "s1", t0,
      request_id: "r2",
      model: "claude-unknown-1",
      output_tokens: 100,
      cost_usd: 0.03
    )

    split = Analytics.cost_by_type(f)

    # The reported cost is twice the list price, so each part doubles.
    assert_in_delta split["output"], 0.002, 1.0e-9
    assert_in_delta split["cache_read"], 0.005, 1.0e-9
    assert_in_delta split["unpriced"], 0.03, 1.0e-9
    assert_in_delta split |> Map.values() |> Enum.sum(), 0.037, 1.0e-9
  end

  test "splits cost into main thread, each subagent type and overhead", %{t0: t0, filters: f} do
    request = fn session, email, id, cost, attrs ->
      log(
        "claude_code.api_request",
        session,
        t0,
        [request_id: id, model: "claude-opus-5-5", cost_usd: cost, "user.email": email] ++ attrs
      )
    end

    # The query sources and subagent attributes of Claude Code 2.1.332.
    request.("s1", "ana@acme.dev", "r1", 0.30, query_source: "repl_main_thread")
    request.("s1", "ana@acme.dev", "r2", 0.02, query_source: "prompt_suggestion")
    request.("s1", "ana@acme.dev", "r3", 0.01, query_source: "generate_session_title")

    for {id, agent} <- [{"r4", "a1"}, {"r5", "a2"}] do
      request.("s1", "ana@acme.dev", id, 0.24,
        query_source: "agent:builtin:general-purpose",
        agent_id: agent,
        "agent.name": "general-purpose"
      )
    end

    request.("s1", "ana@acme.dev", "r6", 0.05,
      query_source: "agent:builtin:Explore",
      agent_id: "a3",
      "agent.name": "Explore"
    )

    # Another person, out of the person filter.
    request.("s2", "bo@acme.dev", "r7", 1.00, query_source: "repl_main_thread")

    # A Codex subagent thread has its own session ID, and its hooks link it
    # to the root session. Its requests are subagent requests.
    log("codex.sse_event", "thread-2", t0,
      "event.kind": "response.completed",
      model: "gpt-5.6-terra",
      input_token_count: 1000,
      output_token_count: 100,
      "user.email": "ana@acme.dev"
    )

    hook(
      "codex",
      "root",
      %{
        "hook_event_name" => "SubagentStart",
        "agent_id" => "thread-2",
        "agent_type" => "default"
      },
      t0
    )

    ana = Map.put(f, :person, "ana@acme.dev")
    split = Analytics.cost_by_thread(ana)

    assert [
             %{thread: "main", type: nil, requests: 1, cost: main},
             %{thread: "subagent", type: "general-purpose", requests: 2, cost: general},
             %{thread: "subagent", type: "Explore", requests: 1},
             %{thread: "subagent", type: "default", requests: 1},
             %{thread: "overhead", type: nil, requests: 2, cost: overhead}
           ] = split

    assert_in_delta main, 0.30, 1.0e-9
    assert_in_delta general, 0.48, 1.0e-9
    assert_in_delta overhead, 0.03, 1.0e-9

    total = ana |> Analytics.cost_by_type() |> Map.values() |> Enum.sum()
    assert_in_delta Enum.sum_by(split, & &1.cost), total, 1.0e-9
  end

  test "groups request cost by session age", %{t0: t0, filters: f} do
    log("claude_code.api_request", "s1", t0,
      request_id: "a",
      cost_usd: 0.01,
      cache_read_tokens: 1000
    )

    log("claude_code.api_request", "s1", DateTime.add(t0, 5 * 3600 - 120),
      request_id: "b",
      cost_usd: 0.05,
      cache_read_tokens: 90_000
    )

    ages = Analytics.cost_by_age(f) |> Map.new(&{&1.label, &1})

    assert ages["under 1 h"].cost_per_request == 0.01
    assert ages["4 to 8 h"].cost_per_request == 0.05
    assert ages["4 to 8 h"].context_per_request == 90_000
  end

  test "counts context by tool from the hook, and from OpenTelemetry only without hook sizes", %{
    t0: t0,
    filters: f
  } do
    # Session s1 has hook sizes, so its OpenTelemetry sizes do not count.
    hook(
      "claude_code",
      "s1",
      %{
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "t1",
        "tool_name" => "Read",
        "tool_result_bytes" => 4000
      },
      t0
    )

    log("claude_code.tool_result", "s1", t0,
      tool_name: "Read",
      tool_use_id: "t1",
      success: true,
      tool_result_size_bytes: 3990
    )

    # Session s2 has only OpenTelemetry sizes.
    log("claude_code.tool_result", "s2", t0,
      tool_name: "Bash",
      tool_use_id: "t2",
      success: true,
      tool_result_size_bytes: 800
    )

    # Codex has only hook sizes.
    hook(
      "codex",
      "c1",
      %{
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "t3",
        "tool_name" => "Bash",
        "tool_result_bytes" => 1200
      },
      t0
    )

    tools = Analytics.context_by_tool(f) |> Map.new(&{&1.tool, &1})

    assert tools["Read"].bytes == 4000
    assert tools["Bash"].bytes == 2000
    assert tools["Bash"].calls == 2
  end

  test "estimates human time from turn ends and prompts when the agent reports none", %{
    t0: t0,
    filters: f
  } do
    log("codex.user_prompt", "c1", t0, prompt_length: 40)
    hook("codex", "c1", %{"hook_event_name" => "Stop"}, DateTime.add(t0, 60))

    hook(
      "codex",
      "c1",
      %{"hook_event_name" => "UserPromptSubmit", "prompt_length" => 12},
      DateTime.add(t0, 360)
    )

    assert Analytics.overview(f).total.human_hours == 300 / 3600
  end

  test "a person filter keeps only the hook rows of that person's sessions", %{t0: t0, filters: f} do
    log("claude_code.user_prompt", "ana-1", t0, prompt_length: 30, "user.email": "ana@acme.dev")
    log("claude_code.user_prompt", "bo-1", t0, prompt_length: 30, "user.email": "bo@acme.dev")

    for {session, bytes} <- [{"ana-1", 1000}, {"bo-1", 9000}] do
      hook(
        "claude_code",
        session,
        %{
          "hook_event_name" => "PostToolUse",
          "tool_use_id" => "#{session}-t",
          "tool_name" => "Read",
          "tool_result_bytes" => bytes
        },
        t0
      )
    end

    assert [%{bytes: 1000}] = Analytics.context_by_tool(Map.put(f, :person, "ana@acme.dev"))
    assert [%{bytes: 10_000}] = Analytics.context_by_tool(f)
  end
end
