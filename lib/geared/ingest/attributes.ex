defmodule Geared.Ingest.Attributes do
  @moduledoc """
  The OpenTelemetry attributes that Geared stores: a closed list of the
  keys that the code reads. Geared drops every other attribute before it
  writes a payload (`Geared.Ingest.scrub/2`) or a row
  (`Geared.Activity.insert/3`), for example the host ID, the operating
  system, the terminal type, organization and account UUIDs, and error
  messages.

  The rows come from the request body before the drop. So a value that
  Geared derives from an attribute outside the list, such as the command
  prefix from `arguments`, is in `data`, but the attribute is not stored.

  Each key has a comment that names the code that reads it. Add a key here
  only together with the code that reads it.
  """

  @keys [
    # Team and person of a row: Geared.Analytics.Query.team_sql/1 and
    # person_sql/1, Geared.Activity.SessionFacts, Geared.Activity.session_teams/1,
    # Geared.Analytics.Sessions.
    # The team of the ingest token replaces team.name (Geared.Ingest).
    "team.name",
    "user.email",
    # The person when the agent sends no email (person_sql/1, SessionFacts).
    "user.account_id",
    "user.id",
    # Device names on the session and data health pages.
    "host.name",
    # Codex auto-review coverage (Geared.Activity.Prices).
    "auth_mode",

    # Autonomous sessions (SessionFacts @headless, Geared.Analytics.Modes),
    # the agent of a row (Normalize.agent/2) and the thread
    # (Normalize.thread/1).
    "service.name",
    "originator",
    "query_source",

    # The version of the agent, for the health page (Geared.Analytics.Health).
    "service.version",

    # The subscription plan of a Claude Code session, for the spend by plan
    # (Geared.Activity.SessionFacts, Geared.Analytics.cost_by_plan/1).
    "anthropic.plan",

    # Session list: project and branch (Geared.Analytics.Sessions,
    # Geared.Rollups "project").
    "project",
    "git.branch",

    # Session and event name of a row (Geared.Ingest.Otlp).
    "session.id",
    "conversation.id",
    "event.name",

    # Codex response events (Normalize.event_kind/2 "codex.sse_event").
    "event.kind",

    # Subagent threads (Normalize.thread/1).
    "agent_id",
    "agent.name",
    "agent_type",

    # Model requests (Normalize.event_kind/2): Claude Code api_request.
    "model",
    "input_tokens",
    "output_tokens",
    "cache_read_tokens",
    "cache_creation_tokens",
    "cache_creation_5m_tokens",
    "cache_creation_1h_tokens",
    "speed",
    "cost_usd",
    "cost_usd_micros",
    "duration_ms",
    "ttft_ms",
    # The model request of an api_request, and of a tool_decision
    # (Normalize.event_kind/2 tool_decision), to pair a decision with its
    # request.
    "request_id",
    # Codex response.completed, and Gemini CLI api_response (input and output).
    "input_token_count",
    "output_token_count",
    "reasoning_token_count",
    "cached_token_count",
    "cache_write_token_count",
    "service_tier",
    # Gemini CLI api_response and tool_call.
    "cached_content_token_count",
    "thoughts_token_count",
    "function_name",
    # Gemini CLI tool_call: the times of the call (Normalize.event_kind/2
    # gemini_cli.tool_call). The permission of the call is in `decision`.
    "start_time",
    "end_time",

    # The turn of a request, tool call, decision or prompt (Normalize, prompt_id).
    "prompt.id",

    # Tool calls (Normalize.event_kind/2 tool_result): the tool, the result,
    # the error type (for example ShellError) and the sizes in bytes.
    "tool_name",
    "success",
    "error_type",
    "tool_input_size_bytes",
    "tool_result_size_bytes",
    "mcp_server",
    "tool_use_id",
    "call_id",

    # Permission decisions (Normalize.event_kind/2 tool_decision), the
    # permission of a Gemini CLI tool_call (Normalize.event_kind/2
    # gemini_cli.tool_call), and the edit decisions of the metric
    # claude_code.code_edit_tool.decision (Normalize.measure/2).
    "decision",
    "source",
    "permission_mode",

    # The measure of a metric point: lines_of_code and active_time
    # (Normalize.measure/2).
    "type",

    # Skill runs (Normalize.event_kind/2 skill_activated): the name of the
    # skill, which Geared.Analytics.Skills reads through the tool rows.
    "skill.name",

    # Prompts (Normalize.event_kind/2 user_prompt): the length, never the text.
    "prompt_length",
    "command_name",
    "command_source",

    # Permission mode changes (Normalize.event_kind/2 permission_mode_changed).
    "from_mode",
    "to_mode",
    "trigger",

    # API errors (Normalize.event_kind/2 api_error): only the status code.
    # Claude Code sends status_code, Codex http.response.status_code.
    "status_code",
    "http.response.status_code",

    # MCP server connections (Normalize.event_kind/2 mcp_server_connection):
    # the status and the server (Geared.Analytics.Mcp.connection_failures/1)
    # and the error code (the session page). The error message is free
    # text, so Geared drops it.
    "status",
    "server_name",
    "error_code",

    # Codex session start (Normalize.event_kind/2 conversation_starts, and
    # the session page).
    "sandbox_policy",
    "approval_policy",
    "reasoning_effort",
    # Cursor Enterprise export: the session and the person, which Otlp copies
    # to the common keys, and the request (Normalize.event_kind/2
    # api_request). The payload keeps them, so derivation reads them again.
    "cursor.conversation.id",
    "cursor.user.email",
    "cursor.user.account_id",
    "cursor.user.id",
    "cursor.event.id",
    "cursor.model.name",
    "cursor.api.request.input_tokens",
    "cursor.api.request.output_tokens",
    "cursor.api.request.cache_read_tokens",
    "cursor.api.request.cache_creation_tokens"
  ]

  @set MapSet.new(@keys)

  @doc "The attribute keys that Geared stores."
  def keys, do: @keys

  def keep?(%{"key" => "host.name", "value" => %{"stringValue" => name} = v}),
    do: map_size(v) == 1 and hostname?(name)

  def keep?(%{"key" => "host.name"}), do: false
  def keep?(kv), do: MapSet.member?(@set, kv["key"])

  def hostname?(name) when is_binary(name) and byte_size(name) in 1..255,
    do:
      String.valid?(name) and String.trim(name) != "" and
        not Regex.match?(~r/[\p{Cc}\p{Cf}]/u, name)

  def hostname?(_), do: false

  @doc """
  The attributes of a row, without the keys that Geared does not store. The
  team name loses the spaces at its ends, and a team name of only spaces is
  no team.
  """
  def take(attributes) do
    kept = attributes |> Map.take(@keys) |> trim_team()
    if hostname?(kept["host.name"]), do: kept, else: Map.delete(kept, "host.name")
  end

  defp trim_team(%{"team.name" => team} = attributes) when is_binary(team) do
    case String.trim(team) do
      "" -> Map.delete(attributes, "team.name")
      team -> Map.put(attributes, "team.name", team)
    end
  end

  defp trim_team(attributes), do: attributes
end
