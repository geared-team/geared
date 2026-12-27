defmodule Geared.Analytics.Alerts do
  @moduledoc """
  The conditions of the tool failure and silence alerts. `Geared.Notify`
  sends an alert when a condition passes its gate, and the home page
  (`GearedWeb.HomeLive`) shows the same rows with their numbers, so the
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

  Both conditions take `by`: `:team` checks each team on its own, and
  `:org` checks the whole org as one group with team nil, for an org that
  does not use teams (`Geared.Accounts.teams?/0`). With `:org`, the team
  names that old tokens still send do not split a condition, and the gate
  counts the events of all teams together.
  """

  import Ecto.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.{Event, SessionFacts}
  alias Geared.Analytics.Query

  @tool Application.compile_env!(:geared, :tool_failure_alert)
  @silence Application.compile_env!(:geared, :silence_alert)

  def tool_config, do: @tool
  def silence_config, do: @silence

  @doc """
  The calls and failures of each team and tool in the window before `now`
  and in the baseline before it, for the teams of `filters` (`:all` or a
  list), grouped `by` `:team` or `:org`. Each row has `team`, `tool`,
  `calls`, `failures`, `rate`, `before_calls`, `before_failures`,
  `before_rate` (nil without calls) and `jump`, true when the row passes
  the gate. Rows with a jump come first.
  """
  def tool_failures(filters, now, by \\ :team) do
    window = DateTime.add(now, -@tool[:window_hours] * 3600)
    base = Map.merge(filters, %{person: nil, agent: nil})

    %{now: current, before: before} =
      Geared.Analytics.concurrently(%{
        now: fn -> tools(Map.merge(base, %{since: window, until: now}), by) end,
        before: fn ->
          since = DateTime.add(window, -@tool[:baseline_days] * 86_400)
          tools(Map.merge(base, %{since: since, until: window}), by)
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

  defp tools(filters, by) do
    Rollups.all(
      "session_hour_tools",
      filters,
      """
      SELECT team, tool, sum(calls)::bigint AS calls, sum(failures)::bigint AS failures
      FROM rows WHERE tool IS NOT NULL GROUP BY 1, 2 HAVING sum(calls) > 0
      """
    )
    |> Enum.reduce(%{}, fn r, acc ->
      Map.update(
        acc,
        {group(by, r.team), r.tool},
        %{calls: r.calls, failures: r.failures},
        &%{calls: &1.calls + r.calls, failures: &1.failures + r.failures}
      )
    end)
  end

  defp group(:team, team), do: team
  defp group(:org, _team), do: nil

  @doc """
  Rebuilds source counts for the given sessions from the UTC hour `since` onward.
  The rollup worker calls this function inside its transaction.
  """
  def refresh(ids, since, until \\ nil) do
    stored = source_window("session_hour_sources", :hour, ids, since, until)
    Repo.delete_all(stored, timeout: :infinity)

    counts =
      from e in source_window(Event, :time, ids, since, until),
        group_by: [e.session_id, fragment("date_trunc('hour', ?)", e.time), e.agent, e.source],
        select: %{
          session_id: e.session_id,
          hour: fragment("date_trunc('hour', ?)", e.time),
          agent: e.agent,
          source: e.source,
          events: count(),
          last_at: max(e.time)
        }

    Repo.insert_all("session_hour_sources", counts, timeout: :infinity)
    :ok
  end

  defp source_window(table, column, ids, since, until) do
    rows = from r in table, where: r.session_id in ^ids and field(r, ^column) >= ^since
    if until, do: where(rows, [r], field(r, ^column) < ^until), else: rows
  end

  @doc """
  The sources of the teams of `filters` with events in the baseline or
  since, at `now`, grouped `by` `:team` or `:org`. Each row has `team`,
  `agent`, `source` (`"otel"` or `"hook"`), `events` (in the baseline),
  `last` (the newest event) and `silent`, true when the row passes the
  gate. Silent rows come first.
  """
  def sources(filters, now, by \\ :team) do
    quiet = DateTime.add(now, -@silence[:silent_hours] * 3600)
    since = DateTime.add(quiet, -@silence[:baseline_days] * 86_400)
    teams = Query.team_keys(filters)
    {h1, h2} = Rollups.split(%{since: since, until: quiet})
    {h3, h4} = Rollups.split(%{since: quiet, until: now})

    %{rows: rows} =
      Repo.query!(
        """
        WITH pending AS (#{Rollups.unbuilt_sessions()}),
        raw AS (
          SELECT session_id, agent, source, time FROM events
          WHERE session_id IS NOT NULL AND (
            (time >= $1 AND time < $8) OR (time >= $9 AND time < $10) OR (time >= $11 AND time < $3)
          )
          UNION ALL
          SELECT session_id, agent, source, time FROM events
          WHERE session_id = ANY(ARRAY(SELECT session_id FROM pending))
            AND ((time >= $8 AND time < $9) OR (time >= $10 AND time < $11))
        ),
        e AS (
          SELECT session_id, agent, source, count(*) FILTER (WHERE time < $2) AS n, max(time) AS last
          FROM raw GROUP BY 1, 2, 3
          UNION ALL
          SELECT session_id, agent, source, CASE WHEN hour < $2 THEN events ELSE 0 END, last_at
          FROM session_hour_sources
          WHERE ((hour >= $8 AND hour < $9) OR (hour >= $10 AND hour < $11))
            AND session_id NOT IN (SELECT session_id FROM pending)
        ),
        f AS (#{SessionFacts.merged_sql("SELECT session_id FROM e")}),
        s AS (
          SELECT #{Query.team_name_sql("coalesce(f.otel_team, f.team)")} AS team,
            e.agent, e.source, e.n, e.last
          FROM e LEFT JOIN f USING (session_id) #{Query.team_name_join("coalesce(f.otel_team, f.team)", 6)}
        )
        SELECT CASE WHEN $5 THEN team END, agent, source, sum(n)::bigint, max(last) FROM s
        WHERE $4::text[] IS NULL OR lower(team) = ANY($4)
        GROUP BY 1, 2, 3
        """,
        [since, quiet, now, teams, by == :team] ++
          Query.team_name_params(filters) ++ [h1, h2, h3, h4]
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
