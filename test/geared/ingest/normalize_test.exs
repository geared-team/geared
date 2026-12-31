defmodule Geared.Ingest.NormalizeTest do
  use ExUnit.Case, async: true

  import Geared.Fixtures
  alias Geared.Ingest.{Normalize, Otlp}

  defp events(name), do: name |> otlp() |> Otlp.events() |> Enum.map(&Normalize.event/1)
  defp metrics(name), do: name |> otlp() |> Otlp.metric_points() |> Enum.map(&Normalize.metric/1)
  defp kind(rows, kind), do: Enum.filter(rows, &(&1.kind == kind))
  defp sum(rows, key), do: rows |> Enum.map(& &1.data[key]) |> Enum.sum()

  test "Codex input tokens exclude cached tokens, like Claude Code" do
    requests = "codex_logs" |> events() |> kind("request")

    assert length(requests) == 3
    assert Enum.all?(requests, &(&1.agent == "codex"))
    assert Enum.all?(requests, &(&1.session_id == "00000000-0000-4000-8000-000000000002"))
    assert sum(requests, "cache_read_tokens") == 20_224
    assert sum(requests, "output_tokens") == 216

    # A warm-up request adds two tokens outside the turn.
    assert sum(requests, "input_tokens") + sum(requests, "output_tokens") == 21_939 + 2
  end

  # A synthetic example for Claude Code 2.1.332 with OTEL_LOG_TOOL_DETAILS=1: the
  # project skill in the folder `hello-dir` has `name: hello`. One session ran
  # `/hello`, and one asked Claude to use the skill through the Skill tool.
  test "Claude Code skill runs keep the skill name from each signal" do
    rows = events("claude_skill_logs")

    assert [%{data: %{"tool" => "Skill", "skill" => "hello"}}] = kind(rows, "tool_result")

    assert rows |> kind("skill") |> Enum.map(& &1.data["skill"]) |> Enum.sort() ==
             ["hello", "hello-dir"]

    assert [%{"command_name" => "hello", "command_source" => "custom"}] =
             for(%{data: %{"command_name" => _} = d} <- kind(rows, "prompt"), do: d)
  end

  test "a skill placeholder is no skill name" do
    for name <- ["custom_skill", "third-party", "custom", "mcp", "", nil, 1] do
      assert Normalize.skill_name(name) == nil
    end

    assert Normalize.skill_name("deploy") == "deploy"
    assert Normalize.skill_name(String.duplicate("a", 80)) == String.duplicate("a", 64)
  end

  test "an MCP tool has one name for every agent and signal" do
    tool = fn name, attrs ->
      Normalize.event(%{name: name, attributes: attrs}).data["tool"]
    end

    params = &JSON.encode!(%{"mcp_server_name" => &1, "mcp_tool_name" => &2})

    # Claude Code with OTEL_LOG_TOOL_DETAILS=1, in a result and a decision.
    for name <- ["claude_code.tool_result", "claude_code.tool_decision"] do
      assert tool.(name, %{
               "tool_name" => "mcp_tool",
               "tool_parameters" => params.("my server", "search.docs")
             }) == "mcp__my_server__search_docs"
    end

    # Without the details the placeholder stays, an MCP call without a name.
    assert tool.("claude_code.tool_result", %{"tool_name" => "mcp_tool"}) == "mcp_tool"

    assert tool.("claude_code.tool_result", %{
             "tool_name" => "mcp_tool",
             "tool_parameters" => params.("", "search")
           }) == "mcp_tool"

    # Older Claude Code and the hooks send the full name already.
    assert tool.("claude_code.tool_result", %{"tool_name" => "mcp__github__get_issue"}) ==
             "mcp__github__get_issue"

    # Codex: the server is a separate attribute, empty for its own tools.
    assert tool.("codex.tool_result", %{"tool_name" => "get_issue", "mcp_server" => "github"}) ==
             "mcp__github__get_issue"

    assert tool.("codex.tool_result", %{
             "tool_name" => "github__get_issue",
             "mcp_server" => "github"
           }) == "mcp__github__get_issue"

    assert "codex_logs" |> events() |> kind("tool_result") |> Enum.map(& &1.data["tool"]) ==
             ["exec_command", "exec"]

    # A Bash call keeps its name, also with other tool parameters.
    assert tool.("claude_code.tool_result", %{
             "tool_name" => "Bash",
             "tool_parameters" => ~s({"full_command":"ls"})
           }) == "Bash"
  end

  test "Claude Code requests keep the cost that Claude Code reports" do
    [request] = "claude_logs" |> events() |> kind("request")

    assert request.agent == "claude_code"
    assert request.data["cost_usd"] == 0.0069684199999999995

    assert Map.take(
             request.data,
             ~w(input_tokens output_tokens cache_read_tokens cache_creation_tokens)
           ) ==
             %{
               "input_tokens" => 2,
               "output_tokens" => 494,
               "cache_read_tokens" => 12_062,
               "cache_creation_tokens" => 33_003
             }
  end

  test "keeps the prompt ID, the permission mode and the slash command of Claude Code rows" do
    claude = events("claude_logs")

    assert [
             %{
               data: %{
                 "permission_mode" => "acceptEdits",
                 "prompt_id" => "redacted-prompt.id",
                 "request_id" => "redacted-request_id"
               }
             }
           ] = kind(claude, "tool_decision")

    assert [%{data: %{"prompt_id" => "redacted-prompt.id"}}] = kind(claude, "request")
    assert Enum.all?(kind(claude, "tool_result"), &(&1.data["prompt_id"] == "redacted-prompt.id"))

    assert [%{"command_name" => "exit", "command_source" => "builtin"}] =
             "claude_interactive_logs"
             |> events()
             |> kind("prompt")
             |> Enum.map(& &1.data)
             |> Enum.filter(&Map.has_key?(&1, "command_name"))

    changed =
      Normalize.event(%{
        name: "claude_code.permission_mode_changed",
        attributes: %{
          "from_mode" => "plan",
          "to_mode" => "default",
          "trigger" => "exit_plan_mode"
        }
      })

    assert %{kind: "permission_mode", data: %{"from_mode" => "plan", "to_mode" => "default"}} =
             changed
  end

  test "Claude keeps the aggregate when the cache split is missing or inconsistent" do
    for {short, long} <- [{0, 0}, {40, 100}] do
      request =
        Normalize.event(%{
          name: "claude_code.api_request",
          attributes: %{
            "cost_usd" => 0,
            "cost_usd_micros" => "2345",
            "cache_creation_tokens" => "100",
            "cache_creation_5m_tokens" => short,
            "cache_creation_1h_tokens" => long
          }
        })

      assert request.data["cache_creation_tokens"] == 100
      refute request.data["cache_creation_1h_tokens"]
      assert request.data["cost_usd"] == 0.002345
    end
  end

  test "gives a request a dedup key only when it has a request ID" do
    request = fn id ->
      Normalize.event(%{name: "claude_code.api_request", attributes: %{"request_id" => id}})
    end

    assert request.("req_1").source_key == "claude_code:request:req_1"
    assert request.("").source_key == nil
    assert request.(nil).source_key == nil
  end

  test "maps tool results and decisions of both agents to the same kinds" do
    claude = events("claude_logs")
    codex = events("codex_logs")

    assert [
             %{data: %{"tool" => "Bash", "success" => false, "error_type" => "ShellError"}},
             %{data: %{"tool" => "Write", "success" => true}}
           ] =
             claude |> kind("tool_result") |> Enum.sort_by(& &1.data["tool"])

    assert [
             %{
               data: %{"decision" => "accept", "decided_by" => "config", "tool" => "exec_command"}
             }
           ] =
             kind(codex, "tool_decision")

    assert codex |> kind("tool_result") |> Enum.all?(& &1.data["success"])
    assert [%{data: %{"prompt_length" => 49}}] = kind(codex, "prompt")
  end

  test "maps every Codex approval value to accept and every other value to reject" do
    decision = fn d ->
      Normalize.event(%{name: "codex.tool_decision", attributes: %{"decision" => d}}).data[
        "decision"
      ]
    end

    for d <-
          ~w(approved approved_for_session approved_with_amendment approved_execpolicy_amendment approved_mcp_policy_amendment approved_with_network_policy_allow accept),
        do: assert(decision.(d) == "accept", d)

    for d <- ~w(denied denied_with_network_policy_deny abort timed_out reject),
        do: assert(decision.(d) == "reject", d)
  end

  test "classifies each row as main thread, subagent or overhead" do
    # The attributes of Claude Code 2.1.332, and the keys of its hooks.
    main = [
      %{"query_source" => "repl_main_thread"},
      %{"query_source" => "sdk"},
      %{"query_source" => "a_source_from_a_later_version"},
      # A hook of a main thread that runs as a named agent has no agent ID.
      %{"agent_type" => "reviewer"},
      %{}
    ]

    for attrs <- main, do: assert(Normalize.thread(attrs) == %{}, inspect(attrs))

    assert Normalize.thread(%{
             "query_source" => "agent:builtin:general-purpose",
             "agent_id" => "a1",
             "agent.name" => "general-purpose"
           }) == %{"thread" => "subagent", "agent_id" => "a1", "agent_type" => "general-purpose"}

    # A tool result of a subagent has only the agent ID.
    assert Normalize.thread(%{"agent_id" => "a1"}) == %{
             "thread" => "subagent",
             "agent_id" => "a1"
           }

    assert Normalize.thread(%{"query_source" => "agent:custom:reviewer"}) ==
             %{"thread" => "subagent", "agent_type" => "reviewer"}

    # A hook of a subagent; an empty type is no type.
    assert Normalize.thread(%{"agent_id" => "a1", "agent_type" => ""}) ==
             %{"thread" => "subagent", "agent_id" => "a1"}

    for source <- ~w(generate_session_title prompt_suggestion),
        do: assert(Normalize.thread(%{"query_source" => source}) == %{"thread" => "overhead"})
  end

  test "log lines that are not events keep no kind" do
    line = "codex_logs" |> events() |> Enum.find(&(&1.name == "log"))

    assert line.agent == "codex"
    assert line.kind == nil
  end

  test "converts agent time to seconds for both agents" do
    [codex_turn] = "codex_metrics" |> metrics() |> Enum.filter(&(&1.measure == "agent_seconds"))
    assert_in_delta codex_turn.value, 9.275, 0.0001
    assert codex_turn.instrument == "histogram"

    claude = metrics("claude_metrics")
    assert Enum.all?(claude, &(&1.agent == "claude_code"))

    assert claude |> Enum.filter(& &1.measure) |> Map.new(&{&1.measure, &1.value}) ==
             %{"lines_added" => 2.0, "lines_removed" => 0.0, "edits_accepted" => 1.0}
  end

  test "Claude Code request events give the same cost and tokens as its metrics" do
    [request] = "claude_logs" |> events() |> kind("request")
    metrics = metrics("claude_metrics")

    metric = fn name, type ->
      Enum.find(metrics, &(&1.name == name and &1.attributes["type"] == type)).value
    end

    assert request.data["cost_usd"] == metric.("claude_code.cost.usage", nil)
    assert request.data["input_tokens"] == metric.("claude_code.token.usage", "input")
    assert request.data["output_tokens"] == metric.("claude_code.token.usage", "output")
    assert request.data["cache_read_tokens"] == metric.("claude_code.token.usage", "cacheRead")

    assert request.data["cache_creation_tokens"] ==
             metric.("claude_code.token.usage", "cacheCreation")
  end

  test "keeps only a command and its subcommand from tool arguments" do
    prefix = fn cmd ->
      Normalize.command_prefix(%{"arguments" => JSON.encode!(%{"cmd" => cmd})})
    end

    assert prefix.(~s(git commit -m "unfinished)) == nil
    assert prefix.("git status --short") == "git status"
    assert prefix.("/usr/bin/git log -5") == "git log"
    assert prefix.("cat secrets/.env") == "cat"
    assert prefix.("ls -la /home/dev") == "ls"
    assert prefix.("PGPASSWORD=hunter2 psql -h db") == "psql"
    assert prefix.("OPENAI_API_KEY=sk-live-xyz uv run app.py") == "uv run"
    assert prefix.("echo sk-proj-abc") == "echo"
    assert prefix.("cat secrets") == "cat"
    assert prefix.("(PORT=8181 TOKEN=abc mix phx.server)") == "mix phx.server"
    assert prefix.("{ echo hi; }") == "echo"
    assert prefix.("'quoted command'") == nil
    assert prefix.(~s(PASSWORD="correct horse battery" make deploy)) == "make deploy"
    assert prefix.("API_KEY=abc\\ def curl x") == "curl"
    assert prefix.("GH_TOKEN=$(cat ~/.secrets/acme-token) gh pr list") == "gh pr"
    assert prefix.("bun acme-payroll-export.ts") == "bun"
    assert Normalize.command_prefix(%{"arguments" => "const r = await tools.exec()"}) == nil

    claude = %{
      "tool_parameters" =>
        JSON.encode!(%{"bash_command" => "mix", "full_command" => "mix test --failed"})
    }

    assert Normalize.command_prefix(claude) == "mix test"
  end

  test "maps the documented Gemini CLI events, without a reported cost" do
    response =
      Normalize.event(%{
        name: "gemini_cli.api_response",
        attributes: %{
          "model" => "gemini-3-pro",
          "input_token_count" => "1200",
          "cached_content_token_count" => "1000",
          "output_token_count" => "80",
          "thoughts_token_count" => "30"
        }
      })

    assert %{agent: "gemini_cli", kind: "request"} = response
    assert response.data["input_tokens"] == 200
    assert response.data["cache_read_tokens"] == 1000
    # Google bills the thinking tokens as output.
    assert response.data["output_tokens"] == 110
    refute Map.has_key?(response.data, "cost_usd")

    assert %{kind: "tool_result", data: %{"tool" => "run_shell_command", "success" => false}} =
             Normalize.event(%{
               name: "gemini_cli.tool_call",
               attributes: %{"function_name" => "run_shell_command", "success" => "false"}
             })

    # The permission and the times of a call stay. A value outside their
    # shape does not.
    call = fn attrs ->
      Normalize.event(%{name: "gemini_cli.tool_call", attributes: attrs}).data
      |> Map.take(~w(decision start_time end_time))
    end

    assert call.(%{
             "decision" => "accept",
             "start_time" => "1764151200000",
             "end_time" => 1_764_151_201_500
           }) ==
             %{
               "decision" => "accept",
               "start_time" => 1_764_151_200_000,
               "end_time" => 1_764_151_201_500
             }

    assert call.(%{"decision" => "secret", "start_time" => "2026-11-26T10:00:00Z"}) == %{}
  end
end
