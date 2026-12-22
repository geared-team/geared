defmodule Geared.SeedSession do
  @moduledoc false
  alias Geared.Activity.Prices

  def attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  def log(at, name, attrs),
    do: %{
      "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
      "body" => %{"stringValue" => name},
      "attributes" => attrs
    }

  def claude(at, attrs, model, tokens) do
    cost = Prices.estimate(model, tokens, DateTime.to_date(at)) || raise "No price for #{model}"

    log(
      at,
      "claude_code.api_request",
      attrs ++
        [attr("model", model), attr("cost_usd", cost)] ++
        Enum.map(tokens, fn {k, v} -> attr(k, v) end)
    )
  end

  # Both telemetry sources use these intervals. Autonomous runs have no human actions.
  def build(id, agent, email, start, finish, autonomous, switched) do
    ids = [
      attr(if(agent == "codex", do: "conversation.id", else: "session.id"), id),
      attr("user.email", email)
    ]

    seconds = DateTime.diff(finish, start)
    count = max(1, div(seconds, 1200))

    slots =
      for i <- 1..count do
        wait = if autonomous or i == count, do: 0, else: Enum.random(30..420)

        %{
          index: i,
          prompt: "#{id}-p#{i}",
          start: DateTime.add(start, div((i - 1) * seconds, count)),
          stop: DateTime.add(start, div(i * seconds, count) - wait),
          wait: wait
        }
      end

    model =
      if switched,
        do: "claude-sonnet-5-5",
        else: Enum.random(~w(claude-opus-5-5 claude-sonnet-5-5 claude-sonnet-5-5))

    requests =
      for t <- slots, j <- 1..3 do
        time = at(t, 5 + (j - 1) * 44)

        if agent == "claude_code" do
          attrs =
            ids ++
              [
                attr("query_source", if(autonomous, do: "sdk", else: "repl_main_thread")),
                attr("request_id", "#{id}-#{t.index}-#{j}")
              ] ++ prompt_id(t, autonomous)

          claude(time, attrs, model, %{
            "input_tokens" => Enum.random(10..400),
            "output_tokens" => Enum.random(200..3000),
            "cache_read_tokens" => Enum.random(20_000..120_000),
            "cache_creation_tokens" => Enum.random(500..6000)
          })
        else
          input = Enum.random(20_000..120_000)

          log(
            time,
            "codex.sse_event",
            ids ++
              [
                attr("originator", if(autonomous, do: "codex_exec", else: "codex-tui")),
                attr("event.kind", "response.completed"),
                attr("model", "gpt-5.6-terra"),
                attr("input_token_count", input),
                attr("cached_token_count", Enum.random(15_000..input)),
                attr("output_token_count", Enum.random(300..4000))
              ]
          )
        end
      end

    calls =
      for t <- slots, j <- 1..4 do
        call(
          "#{id}-t#{t.index}-#{j}",
          agent,
          at(t, 20 * j),
          ids ++ prompt_id(t, autonomous),
          autonomous
        )
      end

    %{
      ids: ids,
      turns: if(autonomous, do: [], else: slots),
      first: hd(slots),
      last: List.last(slots),
      requests: requests,
      calls: calls,
      decisions: for(c <- calls, c.decision, do: c.decision)
    }
  end

  defp call(id, agent, time, ids, autonomous) do
    {tool, fail, range, error} =
      Enum.random([
        {"Bash", 0.04, 200..8000, "ShellError"},
        {"Read", 0.01, 4000..60_000, "Error:ENOENT"},
        {"Read", 0.01, 4000..60_000, "Error:EISDIR"},
        {"Edit", 0.03, 100..1500, "InputValidationError"},
        {"WebFetch", 0.14, 6000..40_000, "AxiosError"},
        {"Grep", 0.0, 300..5000, nil},
        {"mcp__claude-in-chrome__browser_batch", 0.02, 20_000..90_000, "McpError"}
      ])

    bytes = Enum.random(range)
    failed = :rand.uniform() <= fail

    command =
      if tool == "Bash" do
        cmd = Enum.random(["mix test", "git status", "mix format", "npm test", "ls"])
        [attr("tool_parameters", JSON.encode!(%{"full_command" => cmd}))]
      else
        []
      end

    attrs = ids ++ [attr("tool_name", tool), attr("tool_use_id", id)] ++ command
    errors = if failed and agent == "claude_code", do: [attr("error_type", error)], else: []

    result =
      log(
        time,
        "#{agent}.tool_result",
        attrs ++ [attr("success", not failed), attr("tool_result_size_bytes", bytes)] ++ errors
      )

    decision =
      if agent == "claude_code" and not autonomous and tool == "Bash" and :rand.uniform() < 0.35 do
        log(
          DateTime.add(time, -5),
          "claude_code.tool_decision",
          attrs ++ [attr("decision", "accept"), attr("source", "user_temporary")]
        )
      end

    %{at: time, id: id, tool: tool, bytes: bytes, result: result, decision: decision}
  end

  # Estimate typing at five characters per second. A paste or a short
  # interval before the next prompt limits the time at the keyboard.
  def keyboard_seconds(turns, lengths) do
    Enum.zip_with(turns, Enum.drop(lengths, 1), fn t, length -> min(t.wait, length / 5) end)
    |> Enum.sum()
    |> Kernel.*(1.0)
  end

  def skill(ids, id, name, at) do
    call = "#{id}-skill-#{name}"
    bytes = byte_size("Launching skill: #{name}")

    attrs = [
      attr("tool_name", "Skill"),
      attr("tool_use_id", call),
      attr("success", true),
      attr("tool_result_size_bytes", bytes),
      attr("tool_parameters", JSON.encode!(%{"skill_name" => name}))
    ]

    result = log(at, "claude_code.tool_result", ids ++ attrs)
    %{at: at, id: call, tool: "Skill", bytes: bytes, result: result}
  end

  def at(turn, percent),
    do: DateTime.add(turn.start, div(DateTime.diff(turn.stop, turn.start) * percent, 100))

  defp prompt_id(_, true), do: []
  defp prompt_id(turn, false), do: [attr("prompt.id", turn.prompt)]
end
