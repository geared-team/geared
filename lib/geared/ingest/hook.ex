defmodule Geared.Ingest.Hook do
  @moduledoc """
  Reads the JSON that a Claude Code or Codex PostToolUse hook sends after a
  shell command.

  Geared keeps two facts and drops the rest of the JSON, the command output
  included:

  - The pull request URL in the output of `gh pr create`.
  - The commit SHA and the repository after `git commit`.

  The hook command adds headers that the JSON does not have:

  - `x-geared-agent`: `claude_code` or `codex`.
  - `x-geared-repo`: the `origin` remote of the repository.
  - `x-geared-head`: the SHA of `HEAD` after the command.
  - `x-geared-team`: the team, the same as `team.name` in the OpenTelemetry
    resource attributes.
  - `x-geared-time`: the time of the event in Unix seconds. The client sets
    it when it queues the event, so a late event keeps its time.

  Three lifecycle events also count:

  - `Stop`: the end of a turn, for the time that agents wait for a person.
    `background_tasks` is the number of tasks that still run, so the agent
    still works.
  - `UserPromptSubmit`: the start of a turn, with `prompt_id` and
    `prompt_origin` (`Geared.Analytics.Timing`).
  - `SessionStart`: hashes of the configuration files that the client sends
    in `geared_config`, for comparing configurations.

  A subagent belongs to the session of its main thread: Claude Code and
  Codex send that session ID in `session_id`, and the subagent in
  `agent_id`. The rows of a subagent keep `agent_id` in `data`
  (`Geared.Ingest.Normalize.thread/1`). `SubagentStart` and `SubagentStop`
  are rows too, and a turn end with an `agent_id` is a `subagent_stop`, not
  a `turn_end` of the session. In Codex, `agent_id` is the thread ID, which
  OpenTelemetry sends as the session ID of the thread
  (`Geared.Analytics.Query.threads/1`).
  """

  alias Geared.Activity.Command
  alias Geared.Ingest.Normalize

  @agents ~w(claude_code codex gemini_cli cursor opencode)
  @turn_ends ["Stop", "stop", "AfterAgent", "session.idle"]
  @session_starts ["SessionStart", "sessionStart"]
  @turn_starts ["UserPromptSubmit", "BeforeAgent", "beforeSubmitPrompt"]
  @subagent_starts ["SubagentStart"]
  @subagent_stops ["SubagentStop"]

  @doc "The activity rows for one hook call. `headers` is a map with lowercase names."
  # Cursor names the session `conversation_id`, and sends the command and
  # its output at the top level.
  def rows(%{"conversation_id" => id} = body, headers) when not is_map_key(body, "session_id"),
    do: rows(Map.put(body, "session_id", id), headers)

  def rows(%{"session_id" => session} = body, headers) when is_binary(session) do
    command = command(body["tool_input"]) || command(body)
    output = output(body["tool_response"] || body["output"])
    agent = if headers["x-geared-agent"] in @agents, do: headers["x-geared-agent"]
    thread = Normalize.thread(body)
    time = event_time(headers["x-geared-time"])

    # Cursor sends no tool call ID, but a generation ID for each response.
    call =
      body["tool_use_id"] || body["generation_id"] ||
        "#{session}:#{DateTime.to_unix(time, :millisecond)}"

    base = %{
      agent: agent,
      session_id: session,
      time: time,
      attributes: Map.merge(team(headers["x-geared-team"]), person(body["user_email"])),
      data: thread
    }

    event = body["hook_event_name"]

    cond do
      event in @subagent_starts ->
        [
          row(
            base,
            "subagent_start",
            "#{agent}:subagent_start:#{thread["agent_id"]}",
            own_session(agent)
          )
        ]

      event in @subagent_stops or (event in @turn_ends and is_map_key(thread, "agent_id")) ->
        [
          row(
            base,
            "subagent_stop",
            "#{agent}:subagent_stop:#{thread["agent_id"]}:#{DateTime.to_unix(time, :millisecond)}",
            own_session(agent)
          )
        ]

      event in @turn_ends ->
        [
          row(
            base,
            "turn_end",
            "#{agent}:turn_end:#{session}:#{DateTime.to_unix(base.time, :millisecond)}",
            %{"background_tasks" => count(body["background_tasks"])}
          )
        ]

      event in @session_starts ->
        config_rows(base, body["geared_config"])

      # The client keeps only the length of the prompt, its ID and its
      # origin: human, agent, cross_session or task.
      event in @turn_starts ->
        prompt = body["prompt_id"] || DateTime.to_unix(base.time, :millisecond)

        [
          row(
            base,
            "turn_start",
            "#{agent}:turn_start:#{session}:#{prompt}",
            Map.reject(
              %{
                "prompt_length" =>
                  if(is_integer(body["prompt_length"]), do: body["prompt_length"]),
                "prompt_id" => body["prompt_id"],
                "prompt_origin" => body["prompt_origin"]
              },
              fn {_, v} -> is_nil(v) end
            )
          )
        ]

      # A tool call that the client reduced to its sizes.
      is_integer(body["tool_result_bytes"]) ->
        [
          row(base, "tool_size", "#{agent}:tool_size:#{call}", %{
            "tool" => body["tool_name"],
            "input_bytes" => body["tool_input_bytes"],
            "result_bytes" => body["tool_result_bytes"]
          })
        ]

      event == "Usage" ->
        usage_rows(base, body)

      true ->
        pr_rows(base, call, command, output) ++ commit_rows(base, command, output, headers)
    end
  end

  def rows(_body, _headers), do: []

  # OpenCode reports tokens and cost for each assistant message. The Geared
  # plugin sends them as a `Usage` event.
  defp usage_rows(base, %{"message_id" => id} = body) when is_binary(id) do
    tokens = body["tokens"] || %{}
    cache = tokens["cache"] || %{}
    cost = body["cost"]

    data =
      %{
        "model" => body["model"],
        "input_tokens" => tokens["input"] || 0,
        "output_tokens" => tokens["output"] || 0,
        "reasoning_tokens" => tokens["reasoning"] || 0,
        "cache_read_tokens" => cache["read"] || 0,
        "cache_creation_tokens" => cache["write"] || 0,
        "cost_usd" => if(is_number(cost), do: cost * 1.0)
      }
      |> Map.reject(fn {_, v} -> is_nil(v) end)

    [row(base, "request", "#{base.agent}:request:#{id}", data)]
  end

  defp usage_rows(_base, _body), do: []

  # The client sends hashes of the configuration files, never their content.
  defp config_rows(base, %{} = parts) when map_size(parts) > 0 do
    parts =
      Map.filter(parts, fn {k, v} ->
        is_binary(k) and is_binary(v) and v =~ ~r/\A[0-9a-f]{16}\z/
      end)

    fingerprint =
      parts
      |> Enum.sort()
      |> Enum.map_join(";", fn {k, v} -> "#{k}=#{v}" end)
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)
      |> binary_part(0, 12)

    [
      row(base, "session_config", "#{base.agent}:config:#{base.session_id}:#{fingerprint}", %{
        "fingerprint" => fingerprint,
        "parts" => parts
      })
    ]
  end

  defp config_rows(_base, _parts), do: []

  defp pr_rows(base, call, command, output) do
    if Command.pr_create?(command) do
      for link <- Command.pr_links(output) do
        row(base, "pull_request", "#{base.agent}:pr:#{call}:#{link["url"]}", link)
      end
    else
      []
    end
  end

  # The output has the short SHA, and HEAD after the command has the full
  # SHA. When HEAD does not start with the short SHA, the command made the
  # commit in another repository than the one in the repo header, so Geared
  # does not store the pair.
  defp commit_rows(base, command, output, headers) do
    with true <- Command.commit?(command),
         short when is_binary(short) <- Command.commit_sha(output),
         repo when is_binary(repo) <- github_repo(headers["x-geared-repo"]),
         {:ok, sha} <- full_sha(short, headers["x-geared-head"]) do
      [
        row(base, "commit", "commit:#{repo}:#{sha}:#{base.session_id}", %{
          "sha" => sha,
          "repo" => repo
        })
      ]
    else
      _ -> []
    end
  end

  defp full_sha(short, head) when is_binary(head) do
    cond do
      not (head =~ ~r/\A[0-9a-f]{40}\z/) -> {:ok, short}
      String.starts_with?(head, short) -> {:ok, head}
      true -> :other_repo
    end
  end

  defp full_sha(short, _head), do: {:ok, short}

  defp row(base, kind, key, data) do
    Map.merge(base, %{
      source: "hook",
      source_key: key,
      name: "hook.#{kind}",
      kind: kind,
      data: Map.merge(base.data, data)
    })
  end

  # The number of background tasks that still run at a turn end. Old
  # clients sent the list of tasks.
  defp count(n) when is_integer(n), do: n
  defp count(tasks) when is_list(tasks), do: length(tasks)
  defp count(_value), do: 0

  defp command(%{"command" => cmd}) when is_binary(cmd), do: cmd
  defp command(%{"command" => cmd}) when is_list(cmd), do: Enum.join(cmd, " ")
  defp command(%{"cmd" => cmd}), do: command(%{"command" => cmd})
  defp command(_input), do: nil

  # The shape of the tool response is different for each agent and tool, so
  # Geared reads every text value in it.
  defp output(text) when is_binary(text), do: text
  defp output(map) when is_map(map), do: map |> Map.values() |> Enum.map_join("\n", &output/1)
  defp output(list) when is_list(list), do: Enum.map_join(list, "\n", &output/1)
  defp output(_value), do: ""

  @doc """
  The `owner/name` of a GitHub remote URL, or nil for another host.

      iex> Geared.Ingest.Hook.github_repo("git@github.com:acme/api.git")
      "acme/api"
  """
  def github_repo(url) when is_binary(url) do
    case Regex.run(~r{github\.com[:/]+([\w.-]+)/([\w.-]+?)(?:\.git)?/?$}, String.trim(url)) do
      [_, owner, name] -> "#{owner}/#{name}"
      nil -> nil
    end
  end

  def github_repo(_url), do: nil

  # Codex sends the OpenTelemetry rows of a subagent thread with the thread
  # ID as the session ID (`Geared.Analytics.Query.threads/1`).
  defp own_session("codex"), do: %{"own_session" => true}
  defp own_session(_agent), do: %{}

  # A time more than 30 days old or in the future is not trusted.
  defp event_time(value) do
    now = DateTime.utc_now()

    with true <- is_binary(value),
         {secs, ""} <- Integer.parse(value),
         {:ok, time} <- DateTime.from_unix(secs),
         true <- DateTime.diff(now, time) in -300..(30 * 86_400) do
      DateTime.add(time, 0, :microsecond)
    else
      _ -> now
    end
  end

  defp person(email) when is_binary(email) and email != "", do: %{"user.email" => email}
  defp person(_email), do: %{}

  defp team(team) when is_binary(team) and team != "", do: %{"team.name" => team}
  defp team(_team), do: %{}
end
