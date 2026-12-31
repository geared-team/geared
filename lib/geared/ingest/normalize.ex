defmodule Geared.Ingest.Normalize do
  @moduledoc """
  Maps agent-specific telemetry to one model at the ingest boundary.

  Every event gets an `agent`, a common `kind` and a `data` map with common
  keys. Every metric point gets an `agent` and a common `measure` in common
  units. Dashboard queries read only these columns, so they have no branches
  for each agent. Rows that do not map keep `kind` or `measure` as nil.

  Token counts follow one rule for all agents: `input_tokens` excludes cache
  reads and cache writes, which have their own keys. A count is never
  negative: when an agent reports more cached tokens than input tokens,
  `input_tokens` is 0, so no estimated cost is below zero.

  Claude Code sends `prompt.id` on its prompts, requests, tool results and
  decisions. It is `prompt_id` in `data`, so these rows join to their turn.
  A row that arrived before this mapping has it only in `attributes`.
  """

  import Geared.Ingest.Otlp, only: [number: 1]
  alias Geared.Activity.Command

  @doc "Adds agent, kind, data and source_key to a flattened event row."
  def event(row) do
    attrs = row.attributes
    agent = agent(row.name, attrs)
    {kind, data} = event_kind(row.name, attrs)
    data = if kind, do: Map.merge(data, thread(attrs)), else: data

    Map.merge(row, %{
      agent: agent,
      kind: kind,
      data: data,
      source_key: source_key(agent, kind, data)
    })
  end

  @overhead ~w(generate_session_title prompt_suggestion)

  @doc """
  The thread of a row, as `data` keys. A row of the main thread gets no
  keys, so rows from before this rule and unknown sources count as main.

  - A subagent: the row has an `agent_id`, or a `query_source` such as
    `agent:builtin:Explore`. Claude Code sends the subagent requests with
    the session ID of the main thread. Hooks send `agent_id` and
    `agent_type`. The type comes from `agent.name`, `agent_type` or the
    last part of the query source.
  - Overhead: a request that Claude Code makes for itself, such as the
    session title or the next prompt suggestion.
  """
  def thread(attrs) do
    source = attrs["query_source"]
    id = blank_to_nil(attrs["agent_id"])

    type =
      blank_to_nil(attrs["agent.name"]) || blank_to_nil(attrs["agent_type"]) ||
        source_type(source)

    cond do
      id || match?("agent:" <> _, source) ->
        compact(%{"thread" => "subagent", "agent_id" => id, "agent_type" => type})

      source in @overhead ->
        %{"thread" => "overhead"}

      true ->
        %{}
    end
  end

  defp source_type("agent:" <> rest),
    do: rest |> String.split(":") |> List.last() |> blank_to_nil()

  defp source_type(_source), do: nil

  @doc "Adds agent and measure to a flattened metric row, and converts the value to the measure unit."
  def metric(row) do
    {measure, factor} = measure(row.name, row.attributes)

    Map.merge(row, %{
      agent: agent(row.name, row.attributes),
      measure: measure,
      value: row.value * factor
    })
  end

  @doc "The agent that sent a row: `claude_code`, `codex`, `gemini_cli`, `cursor` or nil."
  def agent("claude_code." <> _, _attrs), do: "claude_code"
  def agent("codex." <> _, _attrs), do: "codex"
  def agent("gemini_cli." <> _, _attrs), do: "gemini_cli"

  def agent(_name, attrs) do
    case attrs["service.name"] do
      "claude-code" -> "claude_code"
      "codex" <> _ -> "codex"
      "cursor" -> "cursor"
      _ -> nil
    end
  end

  defp event_kind("claude_code.api_request", a) do
    short = max(int(a["cache_creation_5m_tokens"]), 0)
    long = max(int(a["cache_creation_1h_tokens"]), 0)
    total = max(int(a["cache_creation_tokens"] || short + long), 0)

    # Older responses can have a total without a breakdown. Never add the split to the total.
    split? = short + long == total and total > 0

    {"request",
     compact(%{
       "model" => a["model"],
       "input_tokens" => int(a["input_tokens"]),
       "output_tokens" => int(a["output_tokens"]),
       "cache_read_tokens" => int(a["cache_read_tokens"]),
       "cache_creation_tokens" => total,
       "cache_creation_5m_tokens" => if(split?, do: short),
       "cache_creation_1h_tokens" => if(split?, do: long),
       "speed" => speed(a["speed"]),
       "cost_usd" => claude_cost(a),
       "duration_ms" => int(a["duration_ms"]),
       "ttft_ms" => int(a["ttft_ms"]),
       "request_id" => a["request_id"],
       "prompt_id" => a["prompt.id"]
     })}
  end

  defp event_kind("codex.sse_event", %{"event.kind" => "response.completed"} = a) do
    cached = int(a["cached_token_count"])
    written = int(a["cache_write_token_count"])

    # Output tokens include reasoning tokens, so reasoning is not priced again.
    # Codex sends no cost. The rollups estimate it from the tokens and the
    # price list (`Geared.Activity.Prices`).
    data = %{
      "model" => a["model"],
      "input_tokens" => max(int(a["input_token_count"]) - cached - written, 0),
      "output_tokens" => int(a["output_token_count"]),
      "reasoning_tokens" => int(a["reasoning_token_count"]),
      "cache_read_tokens" => cached,
      "cache_creation_tokens" => written,
      "speed" => speed(a["service_tier"]),
      "ttft_ms" => int(a["ttft_ms"])
    }

    {"request", compact(data)}
  end

  # Gemini CLI, from its documented event names (docs/cli/telemetry.md).
  # Geared has no capture of it yet. Input tokens include cached tokens, as
  # for Codex. Output tokens leave out the thinking tokens, which Google
  # bills at the output price, so `output_tokens` adds them, as Codex output
  # does. Gemini CLI sends no cost: the rollups estimate it from the prices.
  defp event_kind("gemini_cli.api_response", a) do
    cached = int(a["cached_content_token_count"])
    thoughts = int(a["thoughts_token_count"])

    {"request",
     compact(%{
       "model" => a["model"],
       "input_tokens" => max(int(a["input_token_count"]) - cached, 0),
       "output_tokens" => int(a["output_token_count"]) + thoughts,
       "reasoning_tokens" => thoughts,
       "cache_read_tokens" => cached,
       "cache_creation_tokens" => 0
     })}
  end

  # Cursor Enterprise export, from its wire reference. Geared has no
  # capture of it yet. The four token counts have their own token types, so
  # Geared reads input tokens without cache reads and writes. Cursor sends a
  # cost only as a metric without a session, so the rollups estimate the
  # cost from the prices, and a model without a price (such as Auto) has no
  # cost. `cursor.event.id` is the dedupe key of the export: Cursor sends the
  # same ID again when it sends a record again.
  defp event_kind("api_request", %{"service.name" => "cursor"} = a) do
    {"request",
     compact(%{
       "model" => a["cursor.model.name"],
       "input_tokens" => int(a["cursor.api.request.input_tokens"]),
       "output_tokens" => int(a["cursor.api.request.output_tokens"]),
       "cache_read_tokens" => int(a["cursor.api.request.cache_read_tokens"]),
       "cache_creation_tokens" => int(a["cursor.api.request.cache_creation_tokens"]),
       "request_id" => a["cursor.event.id"]
     })}
  end

  # `decision` is how the call got its permission (`accept`, `reject`,
  # `modify` or `auto_accept`), and `start_time` and `end_time` are the
  # times of the call. A later rule can time the approval wait from them.
  # No capture shows their unit yet, so Geared keeps only whole numbers.
  defp event_kind("gemini_cli.tool_call", a) do
    {"tool_result",
     compact(%{
       "tool" => a["function_name"],
       "success" => a["success"] in [true, "true"],
       "duration_ms" => int(a["duration_ms"]),
       "decision" => if(a["decision"] in ~w(accept reject modify auto_accept), do: a["decision"]),
       "start_time" => whole(a["start_time"]),
       "end_time" => whole(a["end_time"])
     })}
  end

  defp event_kind(name, a) when name in ["claude_code.tool_result", "codex.tool_result"] do
    {"tool_result",
     compact(%{
       "tool" => tool_name(a),
       "success" => a["success"] in [true, "true"],
       "duration_ms" => int(a["duration_ms"]),
       "error_type" => blank_to_nil(a["error_type"]),
       "input_bytes" => nil_or_int(a["tool_input_size_bytes"]),
       "result_bytes" => nil_or_int(a["tool_result_size_bytes"]),
       "skill" => skill(a),
       "mcp_server" => blank_to_nil(a["mcp_server"]),
       "call_id" => a["tool_use_id"] || a["call_id"],
       "command" => command_prefix(a),
       "prompt_id" => a["prompt.id"]
     })}
  end

  # `permission_mode` is the mode when the permission check began, for
  # example `default`, `plan` or `acceptEdits` (Claude Code). `request_id`
  # is the model request that asked for the tool, so a later rule can pair
  # the decision with the request.
  defp event_kind(name, a) when name in ["claude_code.tool_decision", "codex.tool_decision"] do
    {"tool_decision",
     compact(%{
       "tool" => tool_name(a),
       "decision" => decision(a["decision"]),
       "decided_by" => decided_by(a["source"]),
       "source" => a["source"],
       "call_id" => a["tool_use_id"] || a["call_id"],
       "command" => command_prefix(a),
       "prompt_id" => a["prompt.id"],
       "permission_mode" => blank_to_nil(a["permission_mode"]),
       "request_id" => blank_to_nil(a["request_id"])
     })}
  end

  # A prompt that runs a slash command has `command_name` (for example
  # `compact`, or `custom` and `mcp` for the commands of a project) and
  # `command_source` (`builtin`, `custom` or `mcp`).
  defp event_kind(name, a)
       when name in ["claude_code.user_prompt", "codex.user_prompt", "gemini_cli.user_prompt"] do
    {"prompt",
     compact(%{
       "prompt_length" => int(a["prompt_length"]),
       "prompt_id" => a["prompt.id"],
       "command_name" => blank_to_nil(a["command_name"]),
       "command_source" => blank_to_nil(a["command_source"])
     })}
  end

  # Claude Code logs `skill_activated` when the Skill tool or a slash command
  # runs a skill. A slash command reports the folder name of a skill, the
  # Skill tool its front matter name (see the example in
  # test/support/fixtures/claude_skill_logs.json).
  defp event_kind("claude_code.skill_activated", a) do
    {"skill", compact(%{"skill" => skill_name(a["skill.name"]), "prompt_id" => a["prompt.id"]})}
  end

  # A signal row (`Geared.Activity.Event.signals/0`): the mode before and
  # after, and the trigger, for example `shift_tab` or `exit_plan_mode`.
  # Geared has no capture of this event yet. The names come from the
  # Claude Code monitoring docs.
  defp event_kind("claude_code.permission_mode_changed", a) do
    {"permission_mode",
     compact(%{
       "from_mode" => blank_to_nil(a["from_mode"]),
       "to_mode" => blank_to_nil(a["to_mode"]),
       "trigger" => blank_to_nil(a["trigger"])
     })}
  end

  # A signal row (`Geared.Activity.Event.signals/0`): an MCP server
  # connected, disconnected or failed to connect. `status` is `connected`,
  # `disconnected` or `failed` (Claude Code monitoring docs). `server` has
  # the characters of the server part of a tool name (`mcp_name/2`), and
  # Claude Code sends it only with OTEL_LOG_TOOL_DETAILS=1. Geared keeps
  # `error_code` and drops `error`, which is free text.
  # test/support/fixtures/claude_mcp_capture.json shows a synthetic example.
  defp event_kind("claude_code.mcp_server_connection", a) do
    server = a["server_name"]

    {"mcp_connection",
     compact(%{
       "status" => blank_to_nil(a["status"]),
       "server" => if(present?(server), do: mcp_part(server)),
       "duration_ms" => nil_or_int(a["duration_ms"]),
       "error_code" => blank_to_nil(a["error_code"])
     })}
  end

  # Only the status code: the error message is free text.
  defp event_kind("claude_code.api_error", a) do
    {"api_error", compact(%{"model" => a["model"], "status_code" => a["status_code"]})}
  end

  defp event_kind("codex.api_request", %{"success" => success} = a)
       when success in [false, "false"] do
    {"api_error", compact(%{"status_code" => a["http.response.status_code"]})}
  end

  defp event_kind("codex.conversation_starts", a) do
    {"session_start",
     compact(%{
       "model" => a["model"],
       "sandbox_policy" => a["sandbox_policy"],
       "approval_policy" => a["approval_policy"],
       "reasoning_effort" => a["reasoning_effort"]
     })}
  end

  defp event_kind(_name, _attrs), do: {nil, %{}}

  # Measure name and the factor that converts the value to the measure unit.
  defp measure("claude_code.lines_of_code.count", %{"type" => "added"}), do: {"lines_added", 1}

  defp measure("claude_code.lines_of_code.count", %{"type" => "removed"}),
    do: {"lines_removed", 1}

  defp measure("claude_code.commit.count", _), do: {"commits", 1}
  defp measure("claude_code.pull_request.count", _), do: {"pull_requests", 1}

  defp measure("claude_code.code_edit_tool.decision", %{"decision" => "accept"}),
    do: {"edits_accepted", 1}

  defp measure("claude_code.code_edit_tool.decision", %{"decision" => "reject"}),
    do: {"edits_rejected", 1}

  defp measure("claude_code.active_time.total", %{"type" => "user"}), do: {"human_seconds", 1}
  defp measure("claude_code.active_time.total", %{"type" => "cli"}), do: {"agent_seconds", 1}
  defp measure("codex.turn.e2e_duration_ms", _), do: {"agent_seconds", 0.001}
  defp measure(_name, _attrs), do: {nil, 1}

  # Claude Code sends request IDs, and Cursor sends event IDs. A request that
  # arrives twice, by OTel and by transcript import or by a resend, keeps one row.
  defp source_key(agent, "request", %{"request_id" => id}) when is_binary(id) and id != "",
    do: "#{agent}:request:#{id}"

  defp source_key(_agent, _kind, _data), do: nil

  # Claude Code sends accept or reject. Codex sends approved, approved_for_session
  # and other approved_* values, or denied, denied_*, abort and timed_out.
  # Every value that is not an approval stopped the tool call.
  defp decision(d) when is_binary(d) do
    if d == "accept" or String.starts_with?(d, "approved"), do: "accept", else: "reject"
  end

  defp decision(_d), do: nil

  # Claude Code: config, hook, user_temporary, user_permanent, user_reject,
  # user_abort. Codex: Config, User.
  defp decided_by(source) when is_binary(source) do
    if String.starts_with?(String.downcase(source), "user"), do: "user", else: "config"
  end

  defp decided_by(_), do: nil

  @doc """
  The command prefix of a tool call. Codex sends the command in
  `arguments`. Claude Code sends it in `tool_parameters.full_command` when
  `OTEL_LOG_TOOL_DETAILS=1` is set.
  """
  def command_prefix(attrs), do: Command.from_json(attrs["arguments"] || attrs["tool_parameters"])

  defp nil_or_int(nil), do: nil
  defp nil_or_int(v), do: int(v)

  defp whole(v) when is_integer(v), do: v

  defp whole(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp whole(_v), do: nil

  @doc """
  The tool name of a tool call or decision. An MCP tool has one name for
  every agent: `mcp__<server>__<tool>`, the name that Claude Code gives
  the model and sends in its hooks. The names come from:

  - Older Claude Code versions and the hooks: `tool_name` is already
    `mcp__<server>__<tool>`.
  - Claude Code now: `tool_name` is the placeholder `mcp_tool` for a
    server that a person added, and `tool_parameters` has
    `mcp_server_name` and `mcp_tool_name` only with
    OTEL_LOG_TOOL_DETAILS=1 (Claude Code monitoring docs). Without them
    the name stays `mcp_tool`, an MCP call without a name.
  - Codex: `mcp_server` names the server of an MCP call, and is empty for
    other tools (test/support/fixtures/codex_logs.json).

  The server and the tool keep letters, digits, `_` and `-`, and the other
  characters become `_`, as Claude Code does, so the names of the hooks
  and of OpenTelemetry match. test/support/fixtures/claude_mcp_capture.json
  shows both names for Claude Code 2.1.335.
  """
  def tool_name(a) do
    with json when is_binary(json) <- a["tool_parameters"],
         {:ok, %{"mcp_server_name" => server, "mcp_tool_name" => tool}} <- JSON.decode(json),
         true <- present?(server) and present?(tool) do
      mcp_name(server, tool)
    else
      _ ->
        server = a["mcp_server"]
        tool = a["tool_name"]
        if present?(server) and present?(tool), do: mcp_name(server, tool), else: tool
    end
  end

  defp present?(v), do: is_binary(v) and String.trim(v) != ""

  defp mcp_name(server, tool) do
    server = mcp_part(server)
    tool = tool |> mcp_part() |> String.replace_prefix("mcp__", "")
    "mcp__#{server}__#{String.replace_prefix(tool, server <> "__", "")}"
  end

  defp mcp_part(name), do: String.replace(name, ~r/[^A-Za-z0-9_-]/, "_")

  # The name of a skill that the Skill tool loaded, from `tool_parameters`,
  # which Claude Code sends with OTEL_LOG_TOOL_DETAILS=1. The key is
  # `skill_name` in the Claude Code monitoring docs and in the synthetic example
  # (test/support/fixtures/claude_skill_logs.json).
  defp skill(%{"tool_name" => "Skill"} = a) do
    with json when is_binary(json) <- a["tool_parameters"],
         {:ok, %{"skill_name" => name}} <- JSON.decode(json) do
      skill_name(name)
    else
      _ -> nil
    end
  end

  defp skill(_a), do: nil

  # Without OTEL_LOG_TOOL_DETAILS=1, Claude Code sends a placeholder instead
  # of the name of a skill that a person or a plugin made. A placeholder is
  # not a skill, so the row has no name.
  @skill_placeholders ~w(custom_skill third-party custom mcp)

  @doc """
  The name of a skill, or nil for a placeholder or an empty value. It keeps
  at most 64 characters, as the skill lists of the client
  (`Geared.Ingest.Hook.installed_skills/1`), so a long name still matches.
  """
  def skill_name(name) when is_binary(name) and name not in ["" | @skill_placeholders],
    do: String.slice(name, 0, 64)

  def skill_name(_name), do: nil

  defp claude_cost(attrs) do
    usd = attrs["cost_usd"] && number(attrs["cost_usd"]) * 1.0
    micros = int(attrs["cost_usd_micros"])

    if (usd || 0) <= 0 and micros > 0, do: micros / 1_000_000, else: usd
  end

  defp speed(value) when value in ["fast", "priority"], do: "fast"
  defp speed(value) when value in ["normal", "standard", "default"], do: "normal"
  defp speed("ultrafast"), do: "ultrafast"
  defp speed(_), do: nil

  defp int(nil), do: 0
  defp int(v), do: v |> number() |> trunc()
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(v), do: v
  defp compact(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)
end
