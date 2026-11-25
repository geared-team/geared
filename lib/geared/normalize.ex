defmodule Geared.Normalize do
  @moduledoc """
  Maps agent-specific telemetry to one model at the ingest boundary.

  Every event gets an `agent`, a common `kind` and a `data` map with common
  keys. Every metric point gets an `agent` and a common `measure` in common
  units. Dashboard queries read only these columns, so they have no branches
  for each agent. Rows that do not map keep `kind` or `measure` as nil.

  Token counts follow one rule for all agents: `input_tokens` excludes cache
  reads and cache writes, which have their own keys.
  """

  import Geared.Otlp, only: [number: 1]

  @doc "Adds agent, kind, data and source_key to a flattened event row."
  def event(row) do
    attrs = row.attributes
    agent = agent(row.name, attrs)
    {kind, data} = event_kind(row.name, attrs)

    Map.merge(row, %{
      agent: agent,
      kind: kind,
      data: data,
      source_key: source_key(agent, kind, data)
    })
  end

  @doc "Adds agent and measure to a flattened metric row, and converts the value to the measure unit."
  def metric(row) do
    {measure, factor} = measure(row.name, row.attributes)

    Map.merge(row, %{
      agent: agent(row.name, row.attributes),
      measure: measure,
      value: row.value * factor
    })
  end

  @doc "The agent that sent a row: `claude_code`, `codex` or nil."
  def agent("claude_code." <> _, _attrs), do: "claude_code"
  def agent("codex." <> _, _attrs), do: "codex"

  def agent(_name, attrs) do
    case attrs["service.name"] do
      "claude-code" -> "claude_code"
      "codex" <> _ -> "codex"
      _ -> nil
    end
  end

  defp event_kind("claude_code.api_request", a) do
    {"request",
     compact(%{
       "model" => a["model"],
       "input_tokens" => int(a["input_tokens"]),
       "output_tokens" => int(a["output_tokens"]),
       "cache_read_tokens" => int(a["cache_read_tokens"]),
       "cache_creation_tokens" => int(a["cache_creation_tokens"]),
       "cost_usd" => float(a["cost_usd"]),
       "duration_ms" => int(a["duration_ms"]),
       "ttft_ms" => int(a["ttft_ms"]),
       "request_id" => a["request_id"]
     })}
  end

  defp event_kind("codex.sse_event", %{"event.kind" => "response.completed"} = a) do
    cached = int(a["cached_token_count"])
    written = int(a["cache_write_token_count"])

    {"request",
     compact(%{
       "model" => a["model"],
       "input_tokens" => int(a["input_token_count"]) - cached - written,
       "output_tokens" => int(a["output_token_count"]),
       "reasoning_tokens" => int(a["reasoning_token_count"]),
       "cache_read_tokens" => cached,
       "cache_creation_tokens" => written,
       "ttft_ms" => int(a["ttft_ms"])
     })}
  end

  defp event_kind(name, a) when name in ["claude_code.tool_result", "codex.tool_result"] do
    {"tool_result",
     compact(%{
       "tool" => a["tool_name"],
       "success" => a["success"] in [true, "true"],
       "duration_ms" => int(a["duration_ms"]),
       "error_type" => blank_to_nil(a["error_type"]),
       "mcp_server" => blank_to_nil(a["mcp_server"]),
       "call_id" => a["tool_use_id"] || a["call_id"],
       "command" => command_prefix(a)
     })}
  end

  defp event_kind(name, a) when name in ["claude_code.tool_decision", "codex.tool_decision"] do
    {"tool_decision",
     compact(%{
       "tool" => a["tool_name"],
       "decision" => decision(a["decision"]),
       "decided_by" => decided_by(a["source"]),
       "source" => a["source"],
       "call_id" => a["tool_use_id"] || a["call_id"],
       "command" => command_prefix(a)
     })}
  end

  defp event_kind(name, a) when name in ["claude_code.user_prompt", "codex.user_prompt"] do
    {"prompt", compact(%{"prompt_length" => int(a["prompt_length"])})}
  end

  defp event_kind("claude_code.api_error", a) do
    {"api_error",
     compact(%{"model" => a["model"], "status_code" => a["status_code"], "error" => a["error"]})}
  end

  defp event_kind("codex.api_request", %{"success" => success} = a)
       when success in [false, "false"] do
    {"api_error",
     compact(%{"status_code" => a["http.response.status_code"], "error" => a["error.message"]})}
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

  # Claude Code sends request IDs. A request that arrives twice, by OTel and
  # by transcript import, keeps one row.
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
  The first word of a shell command, and the second word when it is a
  subcommand, for example `git status`. Codex sends the command in
  `arguments`. Claude Code sends it in `tool_parameters.full_command` when
  `OTEL_LOG_TOOL_DETAILS=1` is set. Paths, flags and arguments are not
  kept, so the prefix holds no file names or secrets.
  """
  def command_prefix(attrs) do
    with json when is_binary(json) <- attrs["arguments"] || attrs["tool_parameters"],
         {:ok, %{} = params} <- Jason.decode(json),
         cmd when is_binary(cmd) <- params["cmd"] || params["command"] || params["full_command"] do
      prefix(cmd)
    else
      _ -> nil
    end
  end

  # Tools whose second word names a subcommand, as in `git status`. For any
  # other tool the second word can be a file name or a secret, so Geared drops it.
  @subcommand_tools ~w(git gh npm pnpm yarn bun npx mix cargo go docker podman kubectl helm
                       uv pip pipx poetry bundle rails make brew terraform aws gcloud dotnet deno)

  defp prefix(cmd) do
    # Command substitutions run another command and can name secret files,
    # so they are removed first. OptionParser.split follows shell quotes and
    # backslashes, so a quoted value stays one word. Leading `NAME=value` words
    # set environment variables and can hold secrets. Subshell and group
    # brackets are not part of the command.
    words =
      cmd
      |> String.replace(~r/\$\([^)]*\)|`[^`]*`/, "")
      |> OptionParser.split()
      |> Enum.map(&String.replace(&1, ~r/^[({]+|[)};]+$/, ""))
      |> Enum.drop_while(&(&1 == "" or &1 =~ ~r/^[A-Za-z_][A-Za-z0-9_]*=/))

    case words do
      [first | rest] -> command_name(Path.basename(first), List.first(rest))
      [] -> nil
    end
  end

  # A subcommand is a lowercase word. Only Mix task names have dots, as in
  # `mix phx.server`. For other tools a dotted word is usually a file name.
  defp subcommand?(_tool, nil), do: false
  defp subcommand?("mix", word), do: word =~ ~r/^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_.]*)*$/
  defp subcommand?(_tool, word), do: word =~ ~r/^[a-z][a-z0-9-]*$/

  # Geared stores a word only when it has the shape of a command name.
  defp command_name(tool, second) do
    cond do
      not (tool =~ ~r/^[A-Za-z0-9_.+-]+$/) ->
        nil

      tool in @subcommand_tools and subcommand?(tool, second) ->
        "#{tool} #{second}"

      true ->
        tool
    end
  end

  defp int(nil), do: 0
  defp int(v), do: v |> number() |> trunc()
  defp float(nil), do: nil
  defp float(v), do: number(v) * 1.0
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(v), do: v
  defp compact(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)
end
