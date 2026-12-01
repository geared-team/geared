defmodule Geared.Analytics.Attention do
  @moduledoc """
  Where human attention goes, and what kind of work the sessions do. All
  of it comes from OpenTelemetry, for Claude Code and Codex.

  - Prompts and short prompts: human prompts (`Geared.Analytics.Timing`),
    and those under 20 characters, such as "continue". They show how often
    a person had to push an agent.
  - Approvals: permission prompts that a person approved by hand, from
    `Geared.Analytics.Permissions.approvals_by_hand/1`, the count of every
    page.
  - Waiting for a reply: the human response time of `Geared.Analytics.Timing`, from the
    end of a turn to the human action that answers it. A wait of more than 15 minutes
    is time away, so it is not in the waits.
  - Waiting for a permission decision: the measured waits of the permission
    prompts (`Geared.Analytics.Permissions.waits/1`). A prompt stops the
    agent inside a turn, so this time is not part of the wait for a reply.
  - Work type: each session gets one type from its tool calls and commits.
  """

  alias Geared.Rollups
  alias Geared.Analytics.Timing

  def attention(filters) do
    p = Timing.prompts(filters)

    approvals = Geared.Analytics.Permissions.approvals_by_hand(filters)
    permission = Geared.Analytics.Permissions.waits(filters)

    [%{sessions: sessions}] =
      Rollups.all(
        "session_hours",
        filters,
        "SELECT count(DISTINCT session_id) FILTER (WHERE events > 0) AS sessions FROM rows"
      )

    %{
      prompts: p.prompts,
      short_prompts: p.short_prompts,
      short_share: if(p.prompts > 0, do: p.short_prompts / p.prompts),
      approvals: approvals,
      sessions: sessions,
      approvals_per_session: if(sessions > 0, do: approvals / sessions),
      wait_hours: p.wait_seconds / 3600,
      waits: p.waits,
      median_wait_seconds: p.median_wait_seconds,
      permission_wait_hours: permission.wait_seconds / 3600,
      permission_waits: permission.waited,
      permission_prompts: permission.prompts,
      median_permission_wait_seconds: permission.median_seconds
    }
  end

  @doc """
  Sessions and spend by work type. A session is "code" when it committed or
  edited files, "research" when a third of its tool calls read the web,
  "operations" when it ran shell commands, "reading" when it only read
  files, and "chat" without tool calls. A subagent thread is part of its
  main session.
  """
  def work_types(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT type, count(*) AS sessions, sum(cost) AS spend FROM (
        SELECT #{work_type_sql()} AS type, sum(cost) AS cost
        FROM rows GROUP BY root HAVING sum(events) > 0
      ) s
      GROUP BY type
      """
    )
    |> Enum.sort_by(&{-&1.sessions, &1.type})
  end

  @doc """
  SQL for the work type of a session (`work_types/1`), an aggregate over
  the `session_hours` rows of one main session.
  """
  def work_type_sql do
    """
    CASE
      WHEN bool_or(committed) THEN 'code'
      WHEN sum(tool_calls) = 0 THEN 'chat'
      WHEN sum(edit_calls) > 0 THEN 'code'
      WHEN sum(web_calls) * 3 >= sum(tool_calls) THEN 'research'
      WHEN sum(shell_calls) > 0 THEN 'operations'
      ELSE 'reading'
    END
    """
  end

  @edit ~w(Edit Write MultiEdit NotebookEdit apply_patch)
  @shell ~w(Bash exec_command shell local_shell)
  @web ~w(WebFetch WebSearch web_search)
  @web_prefix "mcp__claude-in-chrome__"

  @doc """
  The tool names of the categories of work types, for Claude Code and
  Codex: `{edit, shell, web, web_prefix}`. A tool whose name starts with
  `web_prefix` is a web tool too. `Geared.Rollups` counts the calls of
  each category.
  """
  def categories, do: {@edit, @shell, @web, @web_prefix}
end
