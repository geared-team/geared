defmodule Geared.Import.Claude do
  @moduledoc """
  Reads one Claude Code transcript file (`~/.claude/projects/**/*.jsonl`)
  into event and metric rows, the same rows that OpenTelemetry gives.

  Geared keeps lengths, counts and command prefixes. It never keeps prompt
  text, file contents or tool output.

  - Claude Code writes partial token counts while it streams, so each
    request keeps the record with the largest `output_tokens`.
  - Subagent transcripts are separate files with the parent `sessionId`, so
    their requests count for the parent session.
  - Cost comes from `Geared.Import.Prices` and is marked as estimated.
  """

  alias Geared.Activity.Command
  alias Geared.Import.Prices

  @edit_tools ~w(Edit MultiEdit Write NotebookEdit)

  def parse(path) do
    path
    |> File.stream!(:line, read_ahead: 1_000_000)
    |> Stream.map(&decode/1)
    |> Enum.reduce(%{requests: %{}, tools: %{}, rows: [], context: %{}}, &safe_record/2)
    |> finish()
  end

  # A record counts only with a session and a valid timestamp.
  defp decode(line) do
    with {:ok, %{"sessionId" => _, "timestamp" => ts} = d} <- Jason.decode(line),
         {:ok, _, _} <- DateTime.from_iso8601(ts) do
      d
    else
      _ -> nil
    end
  end

  # A record with an unexpected shape is skipped. It must not stop the rest
  # of the file.
  defp safe_record(d, acc) do
    record(d, acc)
  rescue
    _ -> acc
  end

  defp record(nil, acc), do: acc

  defp record(%{"type" => "assistant", "message" => %{} = m} = d, acc) do
    acc = remember_context(acc, d)
    acc = Enum.reduce(List.wrap(m["content"]), acc, &tool_use(&1, &2, d))

    case {m["usage"], m["model"]} do
      {%{} = usage, model} when model != "<synthetic>" -> request(acc, d, m, usage)
      _ -> acc
    end
  end

  defp record(%{"type" => "user", "message" => %{} = m} = d, acc) do
    acc = remember_context(acc, d)

    case m["content"] do
      blocks when is_list(blocks) ->
        if Enum.any?(blocks, &match?(%{"type" => "tool_result"}, &1)),
          do: Enum.reduce(blocks, acc, &tool_result(&1, &2, d)),
          else: prompt(acc, d, text(blocks))

      text when is_binary(text) ->
        prompt(acc, d, text)

      _ ->
        acc
    end
  end

  defp record(_d, acc), do: acc

  defp remember_context(acc, d) do
    context =
      %{
        "project" => d["cwd"] && Path.basename(d["cwd"]),
        "git.branch" => d["gitBranch"],
        "service.version" => d["version"]
      }
      |> Map.reject(fn {_, v} -> v in [nil, ""] end)

    %{acc | context: Map.merge(acc.context, context)}
  end

  defp request(acc, d, m, usage) do
    key = Enum.find([d["requestId"], m["id"], d["uuid"]], &(is_binary(&1) and &1 != ""))
    output = usage["output_tokens"] || 0

    case acc.requests[key] do
      {_, %{"output_tokens" => kept}} when kept >= output -> acc
      _ -> put_in(acc.requests[key], {d, Map.put(usage, "model", m["model"])})
    end
  end

  defp tool_use(%{"type" => "tool_use", "id" => id, "name" => name} = block, acc, _d) do
    input = block["input"] || %{}
    put_in(acc.tools[id], %{name: name, summary: summarize(name, input)})
  end

  defp tool_use(_block, acc, _d), do: acc

  defp tool_result(%{"type" => "tool_result", "tool_use_id" => id} = block, acc, d) do
    tool = acc.tools[id] || %{name: nil, summary: %{}}
    success = block["is_error"] != true

    event =
      row(d, "tool_result", "claude_code:tool:#{id}", %{
        "tool" => tool.name,
        "success" => success,
        "call_id" => id,
        "command" => tool.summary[:command]
      })

    measures = if success, do: measures(tool, id, d), else: []

    links =
      if success and tool.summary[:pr?],
        do: pr_links(d, id, Geared.Import.pr_links(content_text(block["content"]))),
        else: []

    %{acc | rows: [event | measures] ++ links ++ acc.rows}
  end

  defp tool_result(_block, acc, _d), do: acc

  # A resumed session copies earlier records with a new session ID. The key
  # uses the tool call ID, so the copy does not add a second link.
  defp pr_links(d, id, links) do
    for link <- links, do: row(d, "pull_request", "claude_code:pr:#{id}:#{link["url"]}", link)
  end

  defp content_text(text) when is_binary(text), do: text
  defp content_text(blocks) when is_list(blocks), do: text(blocks)
  defp content_text(_), do: ""

  # A prompt is a message that a person typed in the main thread. Newer
  # transcripts mark this with `origin.kind == "human"`. Older ones have no
  # origin, so known injected messages are recognized by their first tag.
  @injected [
    "<task-notification",
    "<system-reminder",
    "<tools-used",
    "<command-",
    "<local-command",
    "Caveat:",
    "[Request interrupted"
  ]

  defp prompt(acc, d, text) do
    trimmed = String.trim(text)

    human? =
      case d["origin"] do
        %{"kind" => kind} ->
          kind == "human"

        _ ->
          !(d["isSidechain"] || d["isMeta"] || d["isCompactSummary"]) and
            not String.starts_with?(trimmed, @injected)
      end

    if human? and trimmed != "" do
      event =
        row(d, "prompt", "claude_code:prompt:#{d["uuid"]}", %{
          "prompt_length" => String.length(text)
        })

      %{acc | rows: [event | acc.rows]}
    else
      acc
    end
  end

  defp summarize("Bash", %{"command" => cmd}) when is_binary(cmd) do
    %{
      command: Command.prefix(cmd),
      commit?: cmd =~ ~r/\bgit\s+(-C\s+\S+\s+)?commit\b/,
      pr?: Geared.Import.pr_create?(cmd)
    }
  end

  defp summarize(name, input) when name in @edit_tools, do: line_changes(name, input)
  defp summarize(_name, _input), do: %{}

  defp line_changes("Write", %{"content" => content}) when is_binary(content),
    do: %{added: count_lines(content), removed: 0}

  defp line_changes("MultiEdit", %{"edits" => edits}) when is_list(edits) do
    Enum.reduce(edits, %{added: 0, removed: 0}, fn edit, acc ->
      change = line_changes("Edit", edit)

      %{
        added: acc.added + Map.get(change, :added, 0),
        removed: acc.removed + Map.get(change, :removed, 0)
      }
    end)
  end

  defp line_changes(_name, %{"old_string" => old, "new_string" => new})
       when is_binary(old) and is_binary(new) do
    List.myers_difference(String.split(old, "\n"), String.split(new, "\n"))
    |> Enum.reduce(%{added: 0, removed: 0}, fn
      {:ins, lines}, acc -> %{acc | added: acc.added + length(lines)}
      {:del, lines}, acc -> %{acc | removed: acc.removed + length(lines)}
      {:eq, _}, acc -> acc
    end)
  end

  defp line_changes(_name, _input), do: %{}

  defp count_lines(""), do: 0
  defp count_lines(text), do: length(String.split(String.trim_trailing(text, "\n"), "\n"))

  defp measures(%{summary: s}, id, d) do
    [
      {"lines_added", s[:added]},
      {"lines_removed", s[:removed]},
      {"commits", if(s[:commit?], do: 1)},
      {"pull_requests", if(s[:pr?], do: 1)}
    ]
    |> Enum.filter(fn {_, v} -> is_integer(v) and v > 0 end)
    |> Enum.map(fn {measure, value} ->
      metric(d, measure, value, "claude_code:#{measure}:#{id}")
    end)
  end

  defp finish(acc) do
    requests =
      for {key, {d, usage}} <- acc.requests do
        tokens = %{
          "input_tokens" => usage["input_tokens"] || 0,
          "output_tokens" => usage["output_tokens"] || 0,
          "cache_read_tokens" => usage["cache_read_input_tokens"] || 0,
          "cache_creation_tokens" => usage["cache_creation_input_tokens"] || 0,
          "cache_creation_1h_tokens" =>
            get_in(usage, ["cache_creation", "ephemeral_1h_input_tokens"]) || 0
        }

        cost = Prices.cost(usage["model"], tokens, usage["speed"])

        data =
          tokens
          |> Map.delete("cache_creation_1h_tokens")
          |> Map.merge(%{
            "model" => usage["model"],
            "request_id" => key,
            "cost_usd" => cost,
            "cost_estimated" => true
          })
          |> Map.reject(fn {_, v} -> is_nil(v) end)

        row(d, "request", "claude_code:request:#{key}", data)
      end

    Enum.map(requests ++ acc.rows, &%{&1 | attributes: Map.merge(&1.attributes, acc.context)})
  end

  defp row(d, kind, key, data) do
    %{
      event: true,
      source_key: key,
      agent: "claude_code",
      name: "claude_code.import.#{kind}",
      kind: kind,
      session_id: d["sessionId"],
      time: Geared.Import.time(d["timestamp"]),
      data: Map.reject(data, fn {_, v} -> is_nil(v) end),
      attributes: %{}
    }
  end

  defp metric(d, measure, value, key) do
    %{
      event: false,
      source_key: key,
      agent: "claude_code",
      name: "claude_code.import.#{measure}",
      measure: measure,
      session_id: d["sessionId"],
      time: Geared.Import.time(d["timestamp"]),
      value: value * 1.0,
      attributes: %{}
    }
  end

  defp text(blocks) do
    blocks |> Enum.filter(&match?(%{"type" => "text"}, &1)) |> Enum.map_join(" ", & &1["text"])
  end
end
