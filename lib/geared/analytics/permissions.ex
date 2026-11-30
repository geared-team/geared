defmodule Geared.Analytics.Permissions do
  @moduledoc "Permission decisions, for the permission prompt report."

  alias Geared.Rollups

  @doc """
  Permission decisions grouped by agent, tool and command prefix. The
  command comes from the tool call with the same call ID, when the agent
  sent one (`Geared.Rollups`). Each decision counts in one column:
  approved by hand (`by_user`), approved by a rule (`automatic`), rejected
  by hand or rejected by a rule. A rule is the configuration or a hook.
  `sessions` counts the main sessions with an approval by hand of the
  row, the sessions of `session_ids/3`.
  """
  def permissions(filters) do
    Rollups.all(
      "session_hour_decisions",
      filters,
      """
      SELECT agent, tool, command, sum(by_user) AS by_user, sum(automatic) AS automatic,
        sum(rejected_by_user) AS rejected_by_user, sum(rejected_by_rule) AS rejected_by_rule,
        count(DISTINCT root) FILTER (WHERE by_user > 0) AS sessions
      FROM rows GROUP BY agent, tool, command
      ORDER BY 4 DESC, sum(decisions) DESC
      """
    )
  end

  @doc """
  The main sessions with an approval by hand of `tool` and `command` in
  `permissions/1`. A nil command is the row of the tool calls without a
  known command, so the sessions are the sessions of one row.
  """
  def session_ids(filters, tool, command) do
    Rollups.all(
      "session_hour_decisions",
      filters,
      """
      SELECT DISTINCT root AS id FROM rows
      WHERE tool = $9 AND command IS NOT DISTINCT FROM $10::text AND by_user > 0
      """,
      [tool, command]
    )
    |> Enum.map(& &1.id)
  end

  @doc """
  Approvals by hand: the tool decisions that a person approved, of every
  tool and session in the filters. Every page shows this one count
  (`GearedWeb.Metrics`), so it is the sum of the `by_user` column of
  `permissions/1`.
  """
  def approvals_by_hand(filters) do
    [%{n: n}] =
      Rollups.all(
        "session_hour_decisions",
        filters,
        "SELECT coalesce(sum(by_user), 0)::bigint AS n FROM rows"
      )

    n
  end

  @doc """
  An allow rule for Claude Code `permissions.allow`, or nil. Geared never
  suggests a rule for all Bash commands: a Bash rule needs a command prefix.
  """
  def suggestion(%{agent: "claude_code", by_user: n}) when n == 0, do: nil
  def suggestion(%{agent: "claude_code", tool: "Bash", command: nil}), do: nil

  def suggestion(%{agent: "claude_code", tool: "Bash", command: command}),
    do: "Bash(#{command} *)"

  def suggestion(%{agent: "claude_code", tool: tool}) when is_binary(tool), do: tool
  def suggestion(_row), do: nil
end
