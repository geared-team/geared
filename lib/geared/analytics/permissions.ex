defmodule Geared.Analytics.Permissions do
  @moduledoc "Permission decisions, for the permission prompt report."

  alias Geared.Rollups

  @doc """
  Permission decisions grouped by agent, tool and command prefix. The
  command comes from the tool call with the same call ID, when the agent
  sent one (`Geared.Rollups`).
  """
  def permissions(filters) do
    Rollups.all(
      "session_hour_decisions",
      filters,
      """
      SELECT agent, tool, command, sum(by_user) AS by_user, sum(rejected) AS rejected,
        sum(automatic) AS automatic
      FROM rows GROUP BY agent, tool, command
      ORDER BY 4 DESC, sum(decisions) DESC
      """
    )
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
