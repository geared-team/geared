defmodule Geared.Analytics.SavingsTest do
  use Geared.DataCase, async: true

  alias Geared.Ingest
  alias Geared.Analytics.Savings

  # List prices per million tokens (config/config.exs):
  # claude-opus-5-5:   $4 input, $0.20 cache read, $20 output, $5 cache write
  # claude-sonnet-5-5: $2 input, $0.10 cache read, $10 output, $2.50 cache write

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

  defp request(session, at, attrs) do
    defaults = [
      request_id: "#{session}-#{DateTime.to_unix(at, :microsecond)}",
      model: "claude-sonnet-5-5",
      input_tokens: 0,
      output_tokens: 0,
      cache_read_tokens: 0,
      cache_creation_tokens: 0
    ]

    log("claude_code.api_request", session, at, Keyword.merge(defaults, attrs))
  end

  defp tool_results(session, at, n) do
    for i <- 1..n//1 do
      log("claude_code.tool_result", session, at,
        tool_name: "Read",
        tool_use_id: "#{session}-t#{i}",
        success: true
      )
    end
  end

  defp tool_size(session, at, call, tool, bytes) do
    Ingest.hook(
      %{
        "session_id" => session,
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => call,
        "tool_name" => tool,
        "tool_result_bytes" => bytes
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  defp by_session(entries) do
    Enum.reduce(entries, %{}, fn e, acc -> Map.update(acc, e.session, e.usd, &(&1 + e.usd)) end)
  end

  setup do
    t0 = DateTime.add(DateTime.utc_now(), -5 * 3600) |> DateTime.truncate(:second)

    %{
      t0: t0,
      filters: %{since: DateTime.add(t0, -60), until: DateTime.utc_now(), teams: :all, agent: nil}
    }
  end

  test "the MCP rows of a Codex exec call are not tool calls of their own", %{t0: t0, filters: f} do
    request("c1", t0, [])

    Ingest.hook(
      %{
        "session_id" => "c1",
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "call_1",
        "tool_name" => "exec",
        "tool_input_bytes" => 150,
        "tool_result_bytes" => 6,
        "mcp_tools" => %{"mcp__docs__search" => 2, "mcp__docs__fetch" => 1}
      },
      %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(t0)}"}
    )

    assert [%{id: "c1", tool_calls: 1}] = Savings.sessions(f)
  end

  test "a small hook overrides large result sizes but preserves skill loads and the larger call count",
       %{t0: t0, filters: f} do
    tool_size("mixed", t0, "mixed-read", "Read", 12)

    log("claude_code.tool_result", "mixed", t0,
      tool_name: "Read",
      tool_use_id: "mixed-read",
      success: true,
      tool_result_size_bytes: 80_000
    )

    log("claude_code.tool_result", "mixed", t0,
      tool_name: "Skill",
      tool_use_id: "mixed-skill",
      success: true,
      tool_result_size_bytes: 40_000,
      tool_parameters: JSON.encode!(%{"skill_name" => "phoenix"})
    )

    request("mixed", DateTime.add(t0, 1), cache_read_tokens: 40_000)
    request("mixed", DateTime.add(t0, 2), cache_read_tokens: 50_000)

    sessions = Savings.sessions(%{f | since: DateTime.add(t0, 2)})
    assert [%{tool_calls: 2, outputs: []}] = sessions
    assert [%{label: "phoenix", usd: usd}] = Savings.skills(sessions)
    assert_in_delta usd, 0.001, 1.0e-9
  end

  test "savings use the speed and cache duration of the request", %{t0: t0, filters: f} do
    request("fast", t0,
      model: "claude-opus-5",
      speed: "fast",
      cache_creation_tokens: 100_000,
      cache_creation_1h_tokens: 100_000,
      cache_read_tokens: 50_000
    )

    assert [%{usd: saving}] =
             f
             |> Savings.sessions()
             |> Savings.model_choice(%{"claude-opus-5" => "claude-opus-5-5"})

    assert_in_delta saving, 0.43, 1.0e-9
  end

  describe "model choice" do
    test "prices small sessions on an expensive model at the cheaper model", %{t0: t0, filters: f} do
      small = [
        model: "claude-opus-5-5",
        input_tokens: 1000,
        output_tokens: 2000,
        cache_read_tokens: 50_000
      ]

      # Small: 10 minutes, 4,000 output tokens, no tool calls.
      request("small", t0, Keyword.put(small, :cost_usd, 0.0))
      request("small", DateTime.add(t0, 600), small)

      # At every limit: 20 minutes, 20,000 output tokens, 15 tool calls.
      request("at-limit", t0, model: "claude-opus-5-5", output_tokens: 10_000)
      request("at-limit", DateTime.add(t0, 1200), model: "claude-opus-5-5", output_tokens: 10_000)
      tool_results("at-limit", t0, 15)

      # Just over one limit each.
      request("too-long", t0, small)
      request("too-long", DateTime.add(t0, 1260), small)
      request("too-much-output", t0, model: "claude-opus-5-5", output_tokens: 20_001)
      request("too-many-tools", t0, small)
      tool_results("too-many-tools", t0, 16)

      # Small, but no cheaper alternative, or no list price.
      request("sonnet", t0, Keyword.put(small, :model, "claude-sonnet-5-5"))
      request("unpriced", t0, Keyword.put(small, :model, "claude-unknown-1"))

      savings = f |> Savings.sessions() |> Savings.model_choice() |> by_session()

      assert Map.keys(savings) |> Enum.sort() == ["at-limit", "small"]

      # One small request on Opus: 1,000 x $4 + 50,000 x $0.20 + 2,000 x $20
      # = $0.054 per million. On Sonnet: 1,000 x $2 + 50,000 x $0.10 +
      # 2,000 x $10 = $0.027. Two requests save 2 x $0.027 = $0.054.
      assert_in_delta savings["small"], 0.054, 1.0e-9
    end
  end

  describe "long sessions" do
    test "prices the context that a new session would not read again", %{t0: t0, filters: f} do
      at = fn i -> DateTime.add(t0, i) end

      # Crosses 200,000 tokens at the second request, then 20 requests at
      # 220,000 and one after a compaction at 80,000.
      request("long", at.(0), cache_read_tokens: 100_000)
      request("long", at.(1), cache_read_tokens: 210_000)
      for i <- 2..21, do: request("long", at.(i), cache_read_tokens: 220_000)
      request("long", at.(22), cache_read_tokens: 80_000)

      # Exactly at the limit: no new session.
      request("at-limit", at.(0), cache_read_tokens: 100_000)
      for i <- 1..30, do: request("at-limit", at.(i), cache_read_tokens: 200_000)

      # Over the limit, but too few later requests to pay for the new session.
      request("short", at.(0), cache_read_tokens: 210_000)
      for i <- 1..3, do: request("short", at.(i), cache_read_tokens: 220_000)

      savings = f |> Savings.sessions() |> Savings.long_sessions() |> by_session()

      assert Map.keys(savings) == ["long"]

      # The new session has 45,000 + 5,000 = 50,000 tokens.
      # Each request at 220,000 reads min(210,000, 220,000) - 50,000 =
      # 160,000 fewer tokens: 160,000 x $0.10 / 1M = $0.016, 20 times = $0.32.
      # After the compaction: (80,000 - 50,000) x $0.10 / 1M = $0.003.
      # The new session writes 50,000 tokens once: 50,000 x ($2.50 - $0.10)
      # / 1M = $0.12, and the 5,000-token summary: 5,000 x $10 / 1M = $0.05.
      # $0.323 - $0.17 = $0.153.
      assert_in_delta savings["long"], 0.153, 1.0e-9
    end

    test "uses the reported cost to scale list prices", %{t0: t0, filters: f} do
      # Each request reports twice its list cost (200,000 x $0.10 / 1M =
      # $0.02), so the saving doubles: 2 x (20 x $0.015 - $0.17) = $0.26.
      request("long", t0, cache_read_tokens: 200_001, cost_usd: 0.0400002)

      for i <- 1..20,
          do: request("long", DateTime.add(t0, i), cache_read_tokens: 200_000, cost_usd: 0.04)

      [%{usd: usd}] =
        f |> Savings.estimates() |> Map.fetch!(:rules) |> Enum.filter(&(&1.id == :long))

      assert_in_delta usd, 0.26, 1.0e-9
    end
  end

  describe "skills" do
    test "prices a loaded skill in each later request that carries it", %{t0: t0, filters: f} do
      at = fn i -> DateTime.add(t0, i) end

      request("s1", at.(0), cache_read_tokens: 30_000)

      log("claude_code.tool_result", "s1", at.(10),
        tool_name: "Skill",
        tool_use_id: "s1-skill",
        success: true,
        tool_result_size_bytes: 40_000,
        tool_parameters: JSON.encode!(%{"skill_name" => "phoenix"})
      )

      # The first request after the load reads the skill as new context.
      request("s1", at.(20), cache_read_tokens: 40_000)
      request("s1", at.(30), cache_read_tokens: 45_000)
      request("s1", at.(40), cache_read_tokens: 50_000)
      # A subagent request has a smaller context, so it does not carry it.
      request("s1", at.(50), cache_read_tokens: 5_000)
      request("s1", at.(60), cache_read_tokens: 55_000)

      entries = f |> Savings.sessions() |> Savings.skills()

      # 40,000 bytes / 4 = 10,000 tokens, read again by 3 requests:
      # 3 x 10,000 x $0.10 / 1M = $0.003.
      assert_in_delta by_session(entries)["s1"], 0.003, 1.0e-9
      assert Enum.all?(entries, &(&1.label == "phoenix"))

      # A skill loaded before the period is still carried in it.
      later = %{f | since: at.(35)}

      assert_in_delta later
                      |> Savings.sessions()
                      |> Savings.skills()
                      |> by_session()
                      |> Map.get("s1"),
                      0.002,
                      1.0e-9
    end

    test "the size of a skill is the skill text of the list, not the short Skill tool result", %{
      t0: t0,
      filters: f
    } do
      at = fn i -> DateTime.add(t0, i) end

      # Claude Code puts a short line in the Skill tool result. Only "k1"
      # has a skill list with the length of the skill text.
      Ingest.hook(
        %{
          "session_id" => "k1",
          "hook_event_name" => "SessionStart",
          "geared_config" => %{
            "skills" => [%{"name" => "phoenix", "scope" => "project", "body_bytes" => 40_000}]
          }
        },
        %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(t0)}"}
      )

      for id <- ["k1", "k2"] do
        request(id, at.(0), cache_read_tokens: 30_000)

        log("claude_code.tool_result", id, at.(10),
          tool_name: "Skill",
          tool_use_id: "#{id}-skill",
          success: true,
          tool_result_size_bytes: 120,
          tool_parameters: JSON.encode!(%{"skill_name" => "phoenix"})
        )

        for i <- [20, 30, 40], do: request(id, at.(i), cache_read_tokens: 50_000)
      end

      savings = f |> Savings.sessions() |> Savings.skills() |> by_session()

      # 40,000 bytes / 4 = 10,000 tokens. The first request after the load
      # reads it as new context, and 2 requests read it again: $0.002.
      assert_in_delta savings["k1"], 0.002, 1.0e-9
      # Without a list, a 120-byte result is not the skill text: no size.
      refute Map.has_key?(savings, "k2")
    end

    test "no request carries more than its cache reads", %{t0: t0, filters: f} do
      request("s2", t0, cache_read_tokens: 30_000)

      log("claude_code.tool_result", "s2", DateTime.add(t0, 10),
        tool_name: "Skill",
        tool_use_id: "s2-skill",
        success: true,
        tool_result_size_bytes: 400_000
      )

      request("s2", DateTime.add(t0, 20), cache_read_tokens: 50_000)
      request("s2", DateTime.add(t0, 30), cache_read_tokens: 60_000)

      # 100,000 skill tokens, but the request reads only 60,000:
      # 60,000 x $0.10 / 1M = $0.006.
      assert [%{usd: usd, label: "skill with no name"}] =
               f |> Savings.sessions() |> Savings.skills()

      assert_in_delta usd, 0.006, 1.0e-9
    end
  end

  describe "large tool outputs" do
    test "sums outputs per request and caps them at the cache read", %{t0: t0, filters: f} do
      tool_size("pair", t0, "a", "Read", 48_000)
      tool_size("pair", t0, "b", "Bash", 48_000)
      for i <- 1..3, do: request("pair", DateTime.add(t0, i), cache_read_tokens: 15_000)

      %{rules: rules, combined: combined} = Savings.estimates(f)
      outputs = Enum.find(rules, &(&1.id == :outputs))
      assert_in_delta outputs.usd, 0.003, 1.0e-9
      assert_in_delta combined, 0.003, 1.0e-9

      for label <- ["Read", "Bash"] do
        assert_in_delta Map.fetch!(Map.new(outputs.labels), label), 0.0015, 1.0e-9
      end
    end

    test "prices large outputs from the hook, and from OpenTelemetry without hook sizes", %{
      t0: t0,
      filters: f
    } do
      at = fn i -> DateTime.add(t0, i) end

      # o1 has hook sizes: 48,000 bytes is large, 39,996 bytes is not, and
      # its OpenTelemetry size does not count.
      request("o1", at.(0), cache_read_tokens: 20_000)
      tool_size("o1", at.(10), "o1-t1", "Read", 48_000)
      tool_size("o1", at.(10), "o1-t2", "Bash", 39_996)

      log("claude_code.tool_result", "o1", at.(10),
        tool_name: "Read",
        tool_use_id: "o1-t1",
        success: true,
        tool_result_size_bytes: 47_990
      )

      request("o1", at.(20), cache_read_tokens: 35_000)
      request("o1", at.(30), cache_read_tokens: 40_000)
      request("o1", at.(40), cache_read_tokens: 45_000)

      # o2 has only OpenTelemetry sizes, exactly at the limit.
      request("o2", at.(0), cache_read_tokens: 20_000)

      log("claude_code.tool_result", "o2", at.(10),
        tool_name: "WebFetch",
        tool_use_id: "o2-t1",
        success: true,
        tool_result_size_bytes: 40_000
      )

      request("o2", at.(20), cache_read_tokens: 35_000)
      request("o2", at.(30), cache_read_tokens: 50_000)

      savings = f |> Savings.sessions() |> Savings.large_outputs() |> by_session()

      # o1: 48,000 / 4 = 12,000 tokens, less a 2,000-token answer = 10,000,
      # read again by 2 requests: 2 x 10,000 x $0.10 / 1M = $0.002.
      assert_in_delta savings["o1"], 0.002, 1.0e-9
      # o2: 40,000 / 4 - 2,000 = 8,000 tokens, once: $0.0008.
      assert_in_delta savings["o2"], 0.0008, 1.0e-9
    end
  end

  test "the combined total counts each request once, at its largest estimate", %{
    t0: t0,
    filters: f
  } do
    request("long", t0, cache_read_tokens: 210_000)

    log("claude_code.tool_result", "long", DateTime.add(t0, 1),
      tool_name: "Skill",
      tool_use_id: "long-skill",
      success: true,
      tool_result_size_bytes: 40_000
    )

    for i <- 2..31, do: request("long", DateTime.add(t0, i), cache_read_tokens: 220_000)

    %{rules: rules, combined: combined} = Savings.estimates(f)
    usd = Map.new(rules, &{&1.id, &1.usd})

    assert usd.skills > 0
    # Each request saves more in the long session rule than in the skill rule.
    assert_in_delta combined, usd.long, 1.0e-9
  end
end
