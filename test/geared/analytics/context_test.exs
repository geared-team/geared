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

  test "a window without requests costs 0 for each type, and not an unknown cost", %{filters: f} do
    assert f |> Analytics.cost_by_type() |> Map.values() |> Enum.uniq() == [0.0]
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

  test "the skill loads take the size of the skill text from the skill list of the session", %{
    t0: t0,
    filters: f
  } do
    hook(
      "claude_code",
      "s1",
      %{
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "skills" => [%{"name" => "phoenix", "scope" => "project", "body_bytes" => 40_000}]
        }
      },
      t0
    )

    # Claude Code puts a short line in the result. "ecto" is in no list.
    for {skill, i} <- Enum.with_index(["phoenix", "phoenix", "ecto"]) do
      log("claude_code.tool_result", "s1", t0,
        tool_name: "Skill",
        tool_use_id: "k#{i}",
        success: true,
        tool_result_size_bytes: 120,
        tool_parameters: Jason.encode!(%{"skill_name" => skill})
      )
    end

    skills = Analytics.skills(f) |> Map.new(&{&1.skill, &1})

    assert %{loads: 2, sessions: 1, tokens_per_load: 10_000} = skills["phoenix"]
    assert %{loads: 1, tokens_per_load: nil} = skills["ecto"]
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
