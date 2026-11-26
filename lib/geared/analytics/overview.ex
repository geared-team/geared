defmodule Geared.Analytics.Overview do
  @moduledoc """
  The three numbers of the home page, for one window, in total and by team.

  - Ratio: deliveries per hour of human attention.
  - Friction: agent spend per delivery, and the share of spend in sessions
    without a commit.
  - Slip: how much of the delivered code survives, how many pull requests
    needed rework, and how many were closed without a merge.

  Definitions:

  - A delivery is an agent pull request (linked through the hook) that was
    merged in the window. The team of a delivery is the team of its first
    linked session.
  - Human attention is the Claude Code active time of type `user`, from
    OpenTelemetry, in the window. Codex reports no human time.
  - Spend is the cost of all model requests in the window, from
    OpenTelemetry. Spend per delivery divides all spend by deliveries, so
    work that did not ship counts too.
  - A number that Geared cannot know is nil, never zero. `Geared.Analytics.Answers`
    turns nil into a sentence that says why.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Analytics.Delivery
  alias Geared.Outcomes.PullRequest

  @doc "The numbers for one window: `total` and a list of `teams`."
  def overview(filters) do
    teams = session_teams()
    deliveries = deliveries(filters, teams)
    human = by_team(human_seconds(filters))
    spend = by_team(spend(filters))
    idle = by_team(spend_without_commit(filters))
    resolved = resolved(filters, teams)

    names =
      [Map.keys(human), Map.keys(spend), Enum.map(deliveries, & &1.team)]
      |> Enum.concat()
      |> Enum.uniq()
      |> Enum.sort_by(&(&1 || "~"))

    team_rows =
      for team <- names do
        numbers(
          team,
          Enum.filter(deliveries, &(&1.team == team)),
          Map.get(human, team, 0.0),
          Map.get(spend, team, 0.0),
          Map.get(idle, team, 0.0),
          Enum.filter(resolved, &(&1.team == team))
        )
      end

    total =
      numbers(
        :total,
        deliveries,
        human |> Map.values() |> Enum.sum(),
        spend |> Map.values() |> Enum.sum(),
        idle |> Map.values() |> Enum.sum(),
        resolved
      )

    %{total: total, teams: team_rows, coverage: Delivery.hook_coverage(filters)}
  end

  defp numbers(team, deliveries, human_seconds, spend, idle, resolved) do
    count = length(deliveries)
    hours = human_seconds / 3600
    merged = Enum.filter(resolved, &(&1.state == "merged"))
    checked = Enum.filter(merged, &(&1.surviving_lines && &1.additions && &1.additions > 0))
    rework_known = Enum.filter(merged, &(&1.commits_after_open != nil))

    %{
      team: team,
      deliveries: count,
      human_hours: hours,
      spend: spend,
      ratio: if(count > 0 and hours > 0, do: count / hours),
      spend_per_delivery: if(count > 0 and spend > 0, do: spend / count),
      idle_share: if(spend > 0, do: idle / spend),
      survival:
        if(checked != [],
          do: Enum.sum_by(checked, & &1.surviving_lines) / Enum.sum_by(checked, & &1.additions)
        ),
      rework:
        if(rework_known != [],
          do: Enum.count(rework_known, &(&1.commits_after_open > 0)) / length(rework_known)
        ),
      rejected: if(resolved != [], do: (length(resolved) - length(merged)) / length(resolved))
    }
  end

  # The team of each session, from its OpenTelemetry rows. Hook rows can
  # come without a team, so the team always comes from here.
  defp session_teams do
    from(e in Event,
      where: not is_nil(e.session_id) and not is_nil(fragment("?->>'team.name'", e.attributes)),
      group_by: e.session_id,
      select: {e.session_id, max(team_sql(e.attributes))}
    )
    |> Repo.all()
    |> Map.new()
  end

  # Merged pull requests with `merged_at` in the window, with the team of
  # the first linked session.
  defp deliveries(filters, teams), do: with_team(linked_prs(filters, :merged_at), filters, teams)

  # Merged or closed pull requests that were resolved in the window.
  defp resolved(filters, teams), do: with_team(linked_prs(filters, :resolved_at), filters, teams)

  defp with_team(prs, filters, teams) do
    prs
    |> Enum.map(&Map.put(&1, :team, teams[&1.session_id]))
    |> Enum.filter(&(is_nil(filters[:team]) or &1.team == filters[:team]))
  end

  defp linked_prs(filters, time_field) do
    first_links =
      from(e in Event,
        where: e.kind == "pull_request",
        distinct: fragment("?->>'url'", e.data),
        order_by: [fragment("?->>'url'", e.data), e.time],
        select: %{url: fragment("?->>'url'", e.data), session_id: e.session_id, agent: e.agent}
      )

    query =
      from(p in PullRequest,
        join: l in subquery(first_links),
        on: l.url == p.url,
        select: %{
          url: p.url,
          state: p.state,
          additions: p.additions,
          surviving_lines: p.surviving_lines,
          commits_after_open: p.commits_after_open,
          session_id: l.session_id,
          agent: l.agent
        }
      )

    query =
      case time_field do
        :merged_at ->
          where(query, [p], p.merged_at >= ^filters.since and p.merged_at < ^filters.until)

        :resolved_at ->
          where(
            query,
            [p],
            p.state in ["merged", "closed"] and
              coalesce(p.merged_at, p.closed_at) >= ^filters.since and
              coalesce(p.merged_at, p.closed_at) < ^filters.until
          )
      end

    query
    |> then(fn q ->
      if filters[:agent], do: where(q, [_p, l], l.agent == ^filters.agent), else: q
    end)
    |> Repo.all()
  end

  defp human_seconds(filters) do
    from(p in MetricPoint,
      where: p.measure == "human_seconds" and p.temporality == delta(),
      group_by: selected_as(:team),
      select: {selected_as(team_sql(p.attributes), :team), sum(p.value)}
    )
    |> scope(filters)
    |> Repo.all()
  end

  defp spend(filters) do
    from(e in requests(filters),
      group_by: selected_as(:team),
      select: {selected_as(team_sql(e.attributes), :team), sum(cost_sql(e.data))}
    )
    |> Repo.all()
  end

  # Spend of sessions in the window that have no commit and no pull request
  # link. A research or operations session is one of them, so this is not
  # waste by itself.
  defp spend_without_commit(filters) do
    delivered =
      from(e in Event,
        where: e.kind in ["commit", "pull_request"],
        distinct: true,
        select: e.session_id
      )

    from(e in requests(filters),
      where: e.session_id not in subquery(delivered),
      group_by: selected_as(:team),
      select: {selected_as(team_sql(e.attributes), :team), sum(cost_sql(e.data))}
    )
    |> Repo.all()
  end

  defp by_team(rows), do: Map.new(rows, fn {team, v} -> {team, v || 0.0} end)
end
