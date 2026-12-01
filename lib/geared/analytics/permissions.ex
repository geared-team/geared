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

  The waits come from `waits/1`: `wait_seconds` is the measured wait of
  the decisions by hand of the row, `approval_wait_seconds` the part of
  the approvals, which an allow rule would remove, and `approvals_waited`
  the approvals by hand with a measured wait.
  """
  def permissions(filters) do
    Rollups.all(
      "session_hour_decisions",
      filters,
      """
      , w AS (
        SELECT agent, tool, command, coalesce(sum(wait), 0)::float8 AS wait_seconds,
          coalesce(sum(wait) FILTER (WHERE decision = 'accept'), 0)::float8 AS approval_wait_seconds,
          count(wait) FILTER (WHERE decision = 'accept') AS approvals_waited
        FROM prompts WHERE decision IS NOT NULL GROUP BY 1, 2, 3
      )
      SELECT d.*, coalesce(w.wait_seconds, 0) AS wait_seconds,
        coalesce(w.approval_wait_seconds, 0) AS approval_wait_seconds,
        coalesce(w.approvals_waited, 0) AS approvals_waited
      FROM (
        SELECT agent, tool, command, sum(by_user) AS by_user, sum(automatic) AS automatic,
          sum(rejected_by_user) AS rejected_by_user, sum(rejected_by_rule) AS rejected_by_rule,
          count(DISTINCT root) FILTER (WHERE by_user > 0) AS sessions
        FROM rows GROUP BY agent, tool, command
      ) d
      LEFT JOIN w ON w.agent IS NOT DISTINCT FROM d.agent AND w.tool IS NOT DISTINCT FROM d.tool
        AND w.command IS NOT DISTINCT FROM d.command
      ORDER BY d.by_user DESC, d.by_user + d.automatic + d.rejected_by_user + d.rejected_by_rule DESC
      """,
      [],
      also: [prompts: "session_hour_prompts"]
    )
  end

  @doc """
  The waits of the permission prompts in the filters. A prompt is a
  decision by hand, or a prompt that opened and got no decision. The wait
  of a prompt is the time from its open (the hook `PermissionRequest`) to
  the decision by hand (the OpenTelemetry `tool_decision`), so it needs
  both rows (`Geared.Rollups`, `session_hour_prompts`). Geared never
  guesses a missing side:

  - `no_open`: decisions by hand with no open, for example from Codex or
    from a machine without the hook.
  - `no_decision`: opens with no decision by hand, for example from a
    machine without OpenTelemetry.

  `waited` counts the prompts with a wait, `wait_seconds` sums their
  waits and `median_seconds` is their median, nil without a wait. `long`
  counts the waits over #{div(Geared.Analytics.Timing.away(), 60)} minutes,
  a person away from the desk, which the total keeps.

  The wait is inside a turn: the agent stops in the middle of its work.
  So it is part of Agent running in `Geared.Analytics.Timing`, not of the
  wait for a reply after a turn.
  """
  def waits(filters) do
    [row] =
      Rollups.all(
        "session_hour_prompts",
        filters,
        """
        SELECT count(*) AS prompts, count(wait) AS waited,
          coalesce(sum(wait), 0)::float8 AS wait_seconds,
          percentile_cont(0.5) WITHIN GROUP (ORDER BY wait) AS median_seconds,
          count(*) FILTER (WHERE decision IS NOT NULL AND wait IS NULL) AS no_open,
          count(*) FILTER (WHERE decision IS NULL) AS no_decision,
          count(*) FILTER (WHERE wait > $9) AS long
        FROM rows
        """,
        [Geared.Analytics.Timing.away()]
      )

    row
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
  `ExitPlanMode` is a plan review, not a tool permission, so it gets no
  rule.
  """
  def suggestion(%{agent: "claude_code", by_user: n}) when n == 0, do: nil
  def suggestion(%{agent: "claude_code", tool: "Bash", command: nil}), do: nil
  def suggestion(%{agent: "claude_code", tool: "ExitPlanMode"}), do: nil

  def suggestion(%{agent: "claude_code", tool: "Bash", command: command}),
    do: "Bash(#{command} *)"

  def suggestion(%{agent: "claude_code", tool: tool}) when is_binary(tool), do: tool
  def suggestion(_row), do: nil
end
