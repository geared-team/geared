defmodule Geared.Analytics.TeamWeeks do
  @moduledoc """
  One row for each team and week: the three outcomes of the home page and
  the parallel sessions of the people of the team. The change impact reads
  these rows.

  Weeks: week `k` is `[anchor + 7k days, anchor + 7(k + 1) days)`. The
  anchor is a whole UTC hour, so each hour row of the rollups falls into
  one week. The change impact puts the anchor at the change, so no week
  mixes the time before and after it.

  Outcomes, with the rules of `Geared.Analytics.Overview` for one week:

  - Leverage: deliveries of interactive sessions per human hour. Nil when
    the week has no such delivery or no human time.
  - Cost: spend per delivery. Nil without a delivery or without spend.
  - Slip: the share of the deliveries that escaped
    (`Geared.Outcomes.Deployments.escaped?/2`). Nil without a delivery.

  A test compares these numbers with `Geared.Analytics.overview/1` for one
  week, so the two cannot drift apart.

  Parallel sessions: a session runs during its human segments
  (`Geared.Analytics.Timing`): from the first human action of a turn to
  its end, for at most 15 minutes after the last action, and through a
  wait of 15 minutes or less. A person is active while at least one of
  their sessions runs. For each team and week, `parallel` is the run time
  of all sessions of its people divided by their active time: the average
  number of sessions that run at the same time while a person is active.
  It is 1 when a person works in one session at a time. Limit: a session
  stops running 15 minutes after the last human action in it, also when
  its turn goes on. So a person with long turns in the background shows
  fewer parallel sessions than they run.
  """

  import Ecto.Query

  alias Geared.{Repo, Rollups}
  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.{Modes, Timing}
  alias Geared.Outcomes.{Deployments, DirectDelivery, PullRequest}

  @week 7 * 86_400
  @buckets ~w(0 1-19 20-99 100-499 500-1999 2000+)

  def week_seconds, do: @week
  def prompt_buckets, do: @buckets

  @doc "The anchor of a time: its UTC hour."
  def anchor(%DateTime{} = t), do: %{Rollups.floor_hour(t) | microsecond: {0, 0}}

  @doc "The window `{since, until}` of week `k`."
  def window(anchor, k),
    do: {DateTime.add(anchor, k * @week), DateTime.add(anchor, (k + 1) * @week)}

  @doc """
  The rows of the weeks `first..last` around `anchor`, for the teams of
  `filters` (`teams`). Each row has `team`, `week` (the index), `since`
  and `until`, and the numbers of the module doc. The rows count all
  agents.
  """
  def rows(filters, anchor, first, last) when first <= last do
    {since, _} = window(anchor, first)
    {_, until} = window(anchor, last)
    f = Map.merge(filters, %{since: since, until: until, person: nil, agent: nil})

    [spend, human, deliveries] =
      [&spend/2, &human/2, &deliveries/2]
      |> Task.async_stream(& &1.(f, anchor), timeout: :infinity)
      |> Enum.map(fn {:ok, part} -> part end)

    [spend, human, deliveries]
    |> Enum.flat_map(&Map.keys/1)
    |> Enum.uniq()
    |> Enum.filter(fn {team, week} -> week in first..last and team_allowed?(f, team) end)
    |> Enum.sort_by(fn {team, week} -> {team || "~", week} end)
    |> Enum.map(fn {team, week} = key ->
      {s, u} = window(anchor, week)

      %{team: team, week: week, since: s, until: u}
      |> Map.merge(outcomes(spend[key], human[key], deliveries[key]))
    end)
  end

  defp team_allowed?(%{teams: :all}, _team), do: true
  defp team_allowed?(%{teams: teams}, team), do: team in teams

  defp outcomes(spend, human, deliveries) do
    spend = (spend && spend.spend) || 0.0
    hours = ((human && human.active) || 0.0) / 3600
    ds = deliveries || []
    count = length(ds)
    interactive = Enum.count(ds, &(&1.mode != :autonomous))

    %{
      deliveries: count,
      human_hours: hours,
      spend: spend,
      parallel: if(human && human.active > 0, do: human.running / human.active),
      leverage: if(interactive > 0 and hours > 0, do: interactive / hours),
      cost: if(count > 0 and spend > 0, do: spend / count),
      slip: if(count > 0, do: Enum.count(ds, & &1.escaped) / count)
    }
  end

  defp bin(column), do: "floor(extract(epoch FROM #{column} - $9::timestamp) / #{@week})::int"

  defp by_key(rows, fun), do: Map.new(rows, &{{&1.team, &1.week}, fun.(&1)})

  # The spend of `Geared.Analytics.Overview`, from the hour rows.
  defp spend(filters, anchor) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT team, #{bin("hour")} AS week,
        coalesce(sum(cost) FILTER (WHERE requests > 0), 0)::float8 AS spend
      FROM rows GROUP BY 1, 2
      """,
      [anchor],
      hours: true
    )
    |> by_key(&Map.take(&1, [:spend]))
  end

  # The human time of `Geared.Analytics.Timing`, cut at the weeks, and the
  # run time of the sessions in it.
  defp human(filters, anchor) do
    Rollups.all(
      "session_spans",
      filters,
      """
      , h AS (#{Timing.human_sql()}),
      c AS (
        SELECT h.team, h.who, b.week,
          greatest(h.s, $9::timestamp + b.week * interval '7 days') AS s,
          least(h.f, $9::timestamp + (b.week + 1) * interval '7 days') AS f
        FROM h CROSS JOIN LATERAL generate_series(
          #{bin("h.s")}, ceil(extract(epoch FROM h.f - $9::timestamp) / #{@week})::int - 1
        ) AS b(week)
        WHERE h.f > h.s
      ),
      u AS (
        SELECT team, week, sum(seconds) AS active
        FROM (#{Timing.union_seconds("SELECT * FROM c", ["team", "week", "who"])}) x
        GROUP BY team, week
      )
      SELECT u.team, u.week, u.active::float8 AS active, r.running::float8 AS running
      FROM u JOIN (
        SELECT team, week, sum(extract(epoch FROM f - s)) AS running FROM c GROUP BY 1, 2
      ) r ON r.team IS NOT DISTINCT FROM u.team AND r.week = u.week
      """,
      [anchor]
    )
    |> by_key(&Map.take(&1, [:active, :running]))
  end

  # The deliveries of `Geared.Analytics.Overview`: agent pull requests that
  # merged in the window (with the session of their first link) and direct
  # pushes, with the team and the mode of their session.
  defp deliveries(filters, anchor) do
    deploy_repos = Deployments.deploy_repos()

    prs =
      from(p in PullRequest,
        left_join: dp in "delivery_production",
        on: dp.repo == p.repo and dp.sha == p.merge_commit_sha,
        where: not is_nil(p.first_linked_at),
        where: p.merged_at >= ^filters.since and p.merged_at < ^filters.until,
        select: %{
          at: p.merged_at,
          repo: p.repo,
          reverted_at: p.reverted_at,
          checks: p.merge_checks,
          escape: dp.escape,
          session_id: p.first_session_id
        }
      )
      |> Repo.all()

    direct =
      from(d in DirectDelivery,
        left_join: dp in "delivery_production",
        on: dp.repo == d.repo and dp.sha == d.sha,
        where: d.committed_at >= ^filters.since and d.committed_at < ^filters.until,
        select: %{
          at: d.committed_at,
          repo: d.repo,
          reverted_at: d.reverted_at,
          checks: d.checks,
          escape: dp.escape,
          session_id: d.session_id
        }
      )
      |> Repo.all()

    all = prs ++ direct
    ids = Enum.map(all, & &1.session_id)
    modes = Modes.of(ids)

    teams = session_teams(ids)

    Enum.group_by(
      all,
      &{teams[&1.session_id], Integer.floor_div(DateTime.diff(&1.at, anchor), @week)},
      &%{mode: modes[&1.session_id], escaped: Deployments.escaped?(&1, deploy_repos)}
    )
  end

  defp session_teams(ids) do
    from(f in SessionFacts,
      where: f.session_id in ^Enum.uniq(ids),
      group_by: f.session_id,
      select: {f.session_id, max(f.otel_team)}
    )
    |> Repo.all()
    |> Map.new()
  end
end
