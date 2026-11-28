defmodule Geared.Analytics.Alerts do
  @moduledoc """
  The conditions of the tool failure and silence alerts. `Geared.Notify`
  sends an alert when a condition passes its gate, and the review page
  (`GearedWeb.ReviewLive`) shows the same rows with their numbers, so the
  page and the alerts agree. The gates count events and windows, never
  people. The thresholds are in config, with a version.

  - Tool failure jump (`config :geared, :tool_failure_alert`): for each
    team and tool, the failure rate of the `window_hours` before `now`
    against the `baseline_days` before that window. The jump needs
    `min_calls` calls in both windows, `min_failures` failures in the
    window and a rise of at least `min_points` percentage points. Calls and
    failures come from `session_hour_tools`, as the tool table of the usage
    page and the `tool_error` drill of the sessions page.
  - Silent source (`config :geared, :silence_alert`): a source is an agent
    and the way that its rows arrive, OpenTelemetry or the hook, for one
    team. A source is silent when it sent at least `min_events` events in
    the `baseline_days` before the last `silent_hours`, and no event in the
    last `silent_hours`. The team of an event is the team of its session,
    as in `Geared.Rollups`. A session without a team gives team nil.
  """

  alias Geared.{Repo, Rollups}
  alias Geared.Activity.SessionFacts

  @tool Application.compile_env!(:geared, :tool_failure_alert)
  @silence Application.compile_env!(:geared, :silence_alert)

  def tool_config, do: @tool
  def silence_config, do: @silence

  @doc """
  The calls and failures of each team and tool in the window before `now`
  and in the baseline before it, for the teams of `filters` (`:all` or a
  list). Each row has `team`, `tool`, `calls`, `failures`, `rate`,
  `before_calls`, `before_failures`, `before_rate` (nil without calls) and
  `jump`, true when the row passes the gate. Rows with a jump come first.
  """
  def tool_failures(filters, now) do
    window = DateTime.add(now, -@tool[:window_hours] * 3600)
    base = Map.merge(filters, %{person: nil, agent: nil})

    %{now: current, before: before} =
      Geared.Analytics.concurrently(%{
        now: fn -> tools(Map.merge(base, %{since: window, until: now})) end,
        before: fn ->
          since = DateTime.add(window, -@tool[:baseline_days] * 86_400)
          tools(Map.merge(base, %{since: since, until: window}))
        end
      })

    for {{team, tool}, r} <- current do
      b = Map.get(before, {team, tool}, %{calls: 0, failures: 0})

      row = %{
        team: team,
        tool: tool,
        calls: r.calls,
        failures: r.failures,
        rate: rate(r),
        before_calls: b.calls,
        before_failures: b.failures,
        before_rate: rate(b)
      }

      Map.put(row, :jump, jump?(row))
    end
    |> Enum.sort_by(&{not &1.jump, -&1.failures, &1.team || "~", &1.tool})
  end

  defp jump?(row) do
    row.calls >= @tool[:min_calls] and row.before_calls >= @tool[:min_calls] and
      row.failures >= @tool[:min_failures] and
      (row.rate - row.before_rate) * 100 >= @tool[:min_points]
  end

  defp rate(%{calls: 0}), do: nil
  defp rate(%{calls: calls, failures: failures}), do: failures / calls

  defp tools(filters) do
    Rollups.all(
      "session_hour_tools",
      filters,
      """
      SELECT team, tool, sum(calls)::bigint AS calls, sum(failures)::bigint AS failures
      FROM rows WHERE tool IS NOT NULL GROUP BY 1, 2 HAVING sum(calls) > 0
      """
    )
    |> Map.new(&{{&1.team, &1.tool}, %{calls: &1.calls, failures: &1.failures}})
  end

  @doc """
  The sources of the teams of `filters` with events in the baseline or
  since, at `now`. Each row has `team`, `agent`, `source` (`"otel"` or
  `"hook"`), `events` (in the baseline), `last` (the newest event) and
  `silent`, true when the row passes the gate. One grouped query reads the
  events of the window once. Silent rows come first.
  """
  def sources(filters, now) do
    quiet = DateTime.add(now, -@silence[:silent_hours] * 3600)
    since = DateTime.add(quiet, -@silence[:baseline_days] * 86_400)
    teams = if filters.teams == :all, do: nil, else: filters.teams

    %{rows: rows} =
      Repo.query!(
        """
        WITH e AS (
          SELECT session_id, agent, source, count(*) FILTER (WHERE time < $2) AS n, max(time) AS last
          FROM events WHERE time >= $1 AND time < $3 AND session_id IS NOT NULL
          GROUP BY 1, 2, 3
        ),
        f AS (#{SessionFacts.merged_sql("SELECT session_id FROM e")}),
        s AS (
          SELECT coalesce(f.otel_team, f.team) AS team, e.agent, e.source, sum(e.n)::bigint AS n,
            max(e.last) AS last
          FROM e LEFT JOIN f USING (session_id) GROUP BY 1, 2, 3
        )
        SELECT team, agent, source, n, last FROM s WHERE $4::text[] IS NULL OR team = ANY($4)
        """,
        [since, quiet, now, teams]
      )

    for [team, agent, source, n, last] <- rows do
      last = DateTime.from_naive!(last, "Etc/UTC")

      %{
        team: team,
        agent: agent,
        source: source,
        events: n,
        last: last,
        silent: n >= @silence[:min_events] and DateTime.compare(last, quiet) == :lt
      }
    end
    |> Enum.sort_by(&{not &1.silent, &1.team || "~", &1.agent || "", &1.source})
  end
end
