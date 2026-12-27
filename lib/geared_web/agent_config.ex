defmodule GearedWeb.AgentConfig do
  @moduledoc """
  The Claude Code and Codex configuration that the setup page and the admin
  page show: the telemetry variables and the hooks. `c` has the server `url`
  and the `token`, which is `""` on a server without tokens.
  """

  # Claude Code and Codex use the same hooks shape. Each agent gets the
  # events that its documentation lists:
  # - PostToolUse: commits, pull requests and the size of every tool result.
  # - UserPromptSubmit and Stop: the start and end of each turn, for human
  #   time, with the prompt features and `ended_with_question`.
  # - SessionStart and SessionEnd: the configuration fingerprint and the end.
  # - SubagentStart and SubagentStop: the start and end of each subagent.
  # - PermissionRequest: the time when a permission prompt opens.
  # - Claude Code Notification: `idle_prompt` and `permission_prompt`.
  # - Claude Code PostToolUseFailure: `is_interrupt`.
  # - Codex Interrupt: an interrupted turn. Its timeout is at most 3 s.
  # - Claude Code StopFailure: a terminal API failure. Both agents report compaction and interrupts.
  @shared_hooks ~w(PostToolUse UserPromptSubmit Stop SessionStart SessionEnd SubagentStart
                   SubagentStop PermissionRequest Interrupt PreCompact PostCompact)
  @agent_hooks %{
    "claude_code" => ~w(Notification PostToolUseFailure StopFailure),
    "codex" => []
  }

  @doc "The hooks block of `agent`."
  def hooks(agent, c) do
    handler = [
      %{"type" => "command", "command" => hook_command(agent, c), "timeout" => 3}
    ]

    Map.new(@shared_hooks ++ @agent_hooks[agent], &{&1, [%{"hooks" => handler}]})
  end

  @doc """
  The hook command of `agent`. The Geared client queues the event on the
  machine and sends it in the background, with retries. It always exits 0,
  so it never fails the tool call.
  """
  def hook_command(agent, c) do
    "geared hook --agent #{agent} --server #{c.url}"
  end

  @doc "The Claude Code telemetry variables, in order."
  def claude_vars(c) do
    [
      {"CLAUDE_CODE_ENABLE_TELEMETRY", "1"},
      {"OTEL_METRICS_EXPORTER", "otlp"},
      {"OTEL_LOGS_EXPORTER", "otlp"},
      {"OTEL_LOG_TOOL_DETAILS", "1"},
      {"OTEL_LOG_USER_PROMPTS", "0"},
      {"OTEL_EXPORTER_OTLP_PROTOCOL", "http/protobuf"},
      {"OTEL_EXPORTER_OTLP_ENDPOINT", c.url}
    ] ++ token_var(c.token)
  end

  defp token_var(""), do: []
  defp token_var(token), do: [{"OTEL_EXPORTER_OTLP_HEADERS", "Authorization=Bearer #{token}"}]

  @doc "The Claude Code OpenTelemetry settings without hooks."
  def claude_settings(c), do: pretty_json(%{"env" => claude_vars(c)})

  @doc "The `env` and `hooks` blocks of `managed-settings.json`."
  def claude_managed(c),
    do: pretty_json([{"env", claude_vars(c)}, {"hooks", hooks("claude_code", c)}])

  def codex_hooks(c), do: pretty_json(%{"hooks" => hooks("codex", c)})

  # The Codex exporter settings, with the token header when there is one.
  defp codex_exporter(c, signal) do
    headers =
      if c.token == "", do: "", else: ~s(, headers = { "Authorization" = "Bearer #{c.token}" })

    ~s({ otlp-http = { endpoint = "#{c.url}/v1/#{signal}", protocol = "binary"#{headers} } })
  end

  def codex_flags(c) do
    """
    codex \\
      -c 'otel.log_user_prompt=false' \\
      -c 'otel.log_agent_responses=false' \\
      -c 'otel.log_guardian_assessments=false' \\
      -c 'otel.log_sse_deltas=false' \\
      -c 'otel.tool_result.max_bytes=0' \\
      -c 'otel.trace_exporter="none"' \\
      -c 'otel.exporter=#{codex_exporter(c, "logs")}' \\
      -c 'otel.metrics_exporter=#{codex_exporter(c, "metrics")}'\
    """
  end

  @doc "The Codex OpenTelemetry settings for logs and metrics."
  def codex_toml(c) do
    """
    [otel]
    log_user_prompt = false
    log_agent_responses = false
    log_guardian_assessments = false
    log_sse_deltas = false
    tool_result.max_bytes = 0
    trace_exporter = "none"
    exporter = #{codex_exporter(c, "logs")}
    metrics_exporter = #{codex_exporter(c, "metrics")}\
    """
  end

  @doc """
  `term` as indented JSON. A list of `{key, value}` pairs is an object with
  the keys in list order, so the variables show in the order of the docs.
  """
  def pretty_json(term) do
    term
    |> :json.format(&pretty_value/3, %{indent: 2})
    |> IO.iodata_to_binary()
    |> String.trim_trailing()
  end

  defp pretty_value([{_, _} | _] = pairs, encode, state),
    do: :json.format_key_value_list(pairs, encode, state)

  defp pretty_value(value, encode, state), do: :json.format_value(value, encode, state)
end
