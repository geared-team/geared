defmodule Geared.Import.Codex do
  @moduledoc """
  Reads one Codex rollout file (`~/.codex/sessions/**/*.jsonl`) into event
  and metric rows, the same rows that OpenTelemetry gives.

  - The session ID is `session_meta.id`, which equals the OpenTelemetry
    `conversation.id`.
  - Newer files have a `token_usage_record` for each model response, with a
    response ID. Older files have `token_count` events, which repeat the last
    usage, so Geared keeps a `token_count` only when its usage changed.
  - Codex input tokens include cached tokens. Geared subtracts them, like
    `Geared.Ingest.Normalize` does for OpenTelemetry.
  - Turn time is the time between the `task_started` and `task_complete`
    events of a turn.
  - Codex reports no cost, and Geared does not estimate one.
  """

  alias Geared.Activity.Command

  def parse(path) do
    lines =
      path
      |> File.stream!(:line, read_ahead: 1_000_000)
      |> Stream.map(&decode/1)
      |> Enum.reject(&is_nil/1)

    records? = Enum.any?(lines, &(&1["type"] == "token_usage_record"))

    acc = %{
      session: nil,
      context: %{},
      model: nil,
      records?: records?,
      last_info: nil,
      tools: %{},
      turns: %{},
      rows: []
    }

    acc = Enum.reduce(lines, acc, &safe_record/2)

    Enum.map(acc.rows, fn row ->
      %{row | session_id: acc.session, attributes: Map.merge(row.attributes, acc.context)}
    end)
  end

  # A record with an unexpected shape is skipped. It must not stop the rest
  # of the file.
  defp safe_record(d, acc) do
    record(d, acc)
  rescue
    _ -> acc
  end

  # A record counts only with a type and a valid timestamp.
  defp decode(line) do
    with {:ok, %{"type" => _, "timestamp" => ts} = d} <- Jason.decode(line),
         {:ok, _, _} <- DateTime.from_iso8601(ts) do
      d
    else
      _ -> nil
    end
  end

  defp record(%{"type" => "session_meta", "payload" => p}, acc) do
    context =
      %{
        "project" => p["cwd"] && Path.basename(p["cwd"]),
        "git.branch" => get_in(p, ["git", "branch"]),
        "service.name" => p["originator"],
        "service.version" => p["cli_version"]
      }
      |> Map.reject(fn {_, v} -> v in [nil, ""] end)

    %{acc | session: p["id"], context: Map.merge(acc.context, context)}
  end

  defp record(%{"type" => "turn_context", "payload" => p}, acc),
    do: %{acc | model: p["model"] || acc.model}

  defp record(%{"type" => "token_usage_record", "payload" => p} = d, acc) do
    add(acc, request(d, "codex:request:#{p["response_id"]}", p["usage"], acc.model))
  end

  defp record(
         %{"type" => "event_msg", "payload" => %{"type" => "token_count", "info" => %{} = info}} =
           d,
         acc
       ) do
    cond do
      acc.records? ->
        acc

      info == acc.last_info ->
        acc

      true ->
        add(
          %{acc | last_info: info},
          request(d, "codex:tokens:#{key(acc, d)}", info["last_token_usage"], acc.model)
        )
    end
  end

  defp record(%{"type" => "event_msg", "payload" => %{"type" => "task_started"} = p} = d, acc) do
    put_in(acc.turns[p["turn_id"]], Geared.Import.time(d["timestamp"]))
  end

  # The event timestamps have millisecond precision. The payload times have
  # whole seconds.
  defp record(%{"type" => "event_msg", "payload" => %{"type" => "task_complete"} = p} = d, acc) do
    case acc.turns[p["turn_id"]] do
      %DateTime{} = started ->
        seconds = DateTime.diff(Geared.Import.time(d["timestamp"]), started, :millisecond) / 1000
        turn = p["turn_id"] || d["ordinal"] || d["timestamp"]
        add(acc, metric(d, "agent_seconds", seconds, "codex:turn:#{acc.session}:#{turn}"))

      nil ->
        acc
    end
  end

  defp record(%{"type" => "response_item", "payload" => %{"type" => type} = p}, acc)
       when type in ["function_call", "custom_tool_call"] do
    args = p["arguments"] || p["input"]
    command = Command.from_json(args)
    pr? = Geared.Import.pr_create?(args)
    put_in(acc.tools[p["call_id"]], %{name: p["name"], command: command, pr?: pr?})
  end

  defp record(%{"type" => "response_item", "payload" => %{"type" => type} = p} = d, acc)
       when type in ["function_call_output", "custom_tool_call_output"] do
    tool = acc.tools[p["call_id"]] || %{name: nil, command: nil, pr?: false}
    success = success?(p["output"])

    links =
      if success and tool.pr? and is_binary(p["output"]),
        do: Geared.Import.pr_links(p["output"]),
        else: []

    acc =
      Enum.reduce(links, acc, fn link, acc ->
        add(acc, row(d, "pull_request", "codex:pr:#{p["call_id"]}:#{link["url"]}", link))
      end)

    add(
      acc,
      row(d, "tool_result", "codex:tool:#{p["call_id"]}", %{
        "tool" => tool.name,
        "success" => success,
        "call_id" => p["call_id"],
        "command" => tool.command
      })
    )
  end

  defp record(
         %{
           "type" => "response_item",
           "payload" => %{"type" => "message", "role" => "user", "content" => content}
         } = d,
         acc
       ) do
    text = content |> List.wrap() |> Enum.map_join(" ", &(&1["text"] || ""))

    # Codex also sends instructions and environment context as user messages.
    if String.starts_with?(String.trim_leading(text), ["<", "# AGENTS.md"]) or
         String.trim(text) == "",
       do: acc,
       else:
         add(
           acc,
           row(d, "prompt", "codex:prompt:#{key(acc, d)}", %{
             "prompt_length" => String.length(text)
           })
         )
  end

  defp record(_d, acc), do: acc

  defp request(d, key, %{} = usage, model) do
    cached = usage["cached_input_tokens"] || 0
    written = usage["cache_write_input_tokens"] || 0

    row(d, "request", key, %{
      "model" => model,
      "input_tokens" => (usage["input_tokens"] || 0) - cached - written,
      "output_tokens" => usage["output_tokens"] || 0,
      "reasoning_tokens" => usage["reasoning_output_tokens"] || 0,
      "cache_read_tokens" => cached,
      "cache_creation_tokens" => written
    })
  end

  defp request(_d, _key, _usage, _model), do: nil

  # A shell tool reports its exit code in the output text.
  defp success?(output) when is_binary(output) do
    case Regex.run(~r/(?:exited with code|Exit code:)\s*(-?\d+)/, output) do
      [_, code] -> code == "0"
      nil -> true
    end
  end

  defp success?(_output), do: true

  defp key(acc, d), do: "#{acc.session}:#{d["ordinal"] || d["timestamp"]}"

  defp add(acc, nil), do: acc
  defp add(acc, row), do: %{acc | rows: [row | acc.rows]}

  defp row(d, kind, key, data) do
    %{
      event: true,
      source_key: key,
      agent: "codex",
      name: "codex.import.#{kind}",
      kind: kind,
      session_id: nil,
      time: Geared.Import.time(d["timestamp"]),
      data: Map.reject(data, fn {_, v} -> is_nil(v) end),
      attributes: %{}
    }
  end

  defp metric(d, measure, value, key) do
    %{
      event: false,
      source_key: key,
      agent: "codex",
      name: "codex.import.#{measure}",
      measure: measure,
      session_id: nil,
      time: Geared.Import.time(d["timestamp"]),
      value: value * 1.0,
      attributes: %{}
    }
  end
end
