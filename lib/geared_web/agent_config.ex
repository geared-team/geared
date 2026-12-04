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
  @shared_hooks ~w(PostToolUse UserPromptSubmit Stop SessionStart SessionEnd SubagentStart
                   SubagentStop PermissionRequest)
  @agent_hooks %{
    "claude_code" => ~w(Notification PostToolUseFailure),
    "codex" => ~w(Interrupt)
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
    token_flag = if c.token == "", do: "", else: " --token #{c.token}"
    "geared hook --agent #{agent} --server #{c.url}#{token_flag}"
  end

  @doc "The Claude Code telemetry variables, in order."
  def claude_vars(c) do
    [
      {"CLAUDE_CODE_ENABLE_TELEMETRY", "1"},
      {"OTEL_METRICS_EXPORTER", "otlp"},
      {"OTEL_LOGS_EXPORTER", "otlp"},
      {"OTEL_LOG_TOOL_DETAILS", "1"},
      {"OTEL_EXPORTER_OTLP_ENDPOINT", c.url}
    ] ++ token_var(c.token)
  end

  defp token_var(""), do: []
  defp token_var(token), do: [{"OTEL_EXPORTER_OTLP_HEADERS", "Authorization=Bearer #{token}"}]

  @doc "The `env` and `hooks` blocks of `managed-settings.json`."
  def claude_managed(c) do
    Jason.encode!(
      Jason.OrderedObject.new([
        {"env", Jason.OrderedObject.new(claude_vars(c))},
        {"hooks", hooks("claude_code", c)}
      ]),
      pretty: true
    )
  end
end
