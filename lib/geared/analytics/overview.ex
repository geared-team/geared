defmodule Geared.Analytics.Overview do
  @moduledoc """
  The three numbers of the home page, for one window, in total and by team.

  - Leverage: deliveries per hour of human attention.
  - Cost: agent spend per delivery, and the share of spend in sessions
    without a commit.
  - Slip: the escape rate of the deliveries, then how much of the delivered
    code survives, how many pull requests needed follow-up commits, and how
    many were closed without a merge.

  Definitions:

  - A delivery is an agent pull request (linked through the hook) that was
    merged in the window, or an agent commit that reached the default
    branch in the window without a pull request
    (`Geared.Outcomes.Deployments`). The team of a delivery is the team of
    its first linked session, or of the session of the commit.
  - Leverage counts only the deliveries of interactive sessions. A delivery
    from an autonomous session (`Geared.Analytics.Modes`), a direct push
    included, had no person in its session, so it is in
    `autonomous_deliveries` and not in the ratio.
  - Escape has one rule for each repository. A repository with a
    successful production deployment uses the production rule: reverted
    after it reached production, or in a failed or rolled back deployment.
    The other repositories use the merge rule: reverted on the default
    branch, or the checks on the merge commit (or the pushed commit)
    failed.
  - The size of a delivery is the lines added plus the lines deleted of a
    merged pull request. A direct push has no line counts, so
    `median_size` is the median over the merged pull requests of
    interactive sessions with line counts, the deliveries of Leverage, and
    `sized` is their count. A size does not change Leverage: it shows when
    Leverage rose only because the changes became smaller.
  - Human attention is the human time of `Geared.Analytics.Timing`: for
    each person, the union of the human segments of their interactive
    sessions in the window. The total is the sum over the people, so a
    person who works for two teams counts once in the total.
  - Spend is the cost of all model requests in the window, from
    OpenTelemetry. Spend per delivery divides all spend by deliveries, so
    work that did not ship counts too.
  - A number that Geared cannot know is nil, never zero. `Geared.Analytics.Answers`
    turns nil into a sentence that says why.
  - The team rows follow the minimum group (`Geared.Analytics.Privacy`).
    `withheld` is true when the total must not show, because it would give
    the numbers of a small team by subtraction.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.{Delivery, Privacy, Stats, Timing}
  alias Geared.Outcomes.{Deployments, DirectDelivery, PullRequest}

  @doc """
  The numbers for one window: `total` and a list of `teams`. `human` is the
  result of `Geared.Analytics.Timing.human_seconds/1` for the window, when
  the caller has it already.
  """
  def overview(filters, human \\ nil) do
    deploy_repos = Deployments.deploy_repos()
    # The minimum group needs the deliveries of all agents
    # (`Geared.Analytics.Privacy.cells/2`), so the agent filter applies here.
    all_agents = Map.put(filters, :agent, nil)
    delivered = merged_prs(all_agents) ++ direct_deliveries(all_agents)
    resolved = linked_prs(all_agents, :resolved_at)
    teams = session_teams(Enum.map(delivered ++ resolved, & &1.session_id))
    cells = Privacy.cells(filters, team_pairs(delivered ++ resolved, filters, teams))
    deliveries = delivered |> Enum.filter(&agent?(filters, &1)) |> deliveries(filters, teams)
    human = human || Timing.human_seconds(filters)
    spend = spend(filters)
    resolved = resolved |> Enum.filter(&agent?(filters, &1)) |> with_team(filters, teams)

    names =
      [Map.keys(human.teams), Map.keys(spend), Enum.map(deliveries, & &1.team)]
      |> Enum.concat()
      |> Enum.uniq()
      |> Enum.sort_by(&(&1 || "~"))

    team_numbers = fn label, teams ->
      numbers(
        label,
        Enum.filter(deliveries, &(&1.team in teams)),
        Enum.sum_by(teams, &Map.get(human.teams, &1, 0.0)),
        Enum.sum_by(teams, &(spend |> Map.get(&1, %{}) |> Map.get(:spend, 0.0))),
        Enum.sum_by(teams, &(spend |> Map.get(&1, %{}) |> Map.get(:idle, 0.0))),
        Enum.filter(resolved, &(&1.team in teams)),
        deploy_repos
      )
    end

    {team_rows, total_shown?} =
      names
      |> Enum.map(&team_numbers.(&1, [&1]))
      |> min_group(
        filters,
        Privacy.team_people(filters, cells),
        &team_numbers.(Privacy.other(), &1)
      )

    total =
      numbers(
        :total,
        deliveries,
        human.total,
        spend |> Map.values() |> Enum.sum_by(& &1.spend),
        spend |> Map.values() |> Enum.sum_by(& &1.idle),
        resolved,
        deploy_repos
      )

    %{
      total: total,
      teams: team_rows,
      withheld: not total_shown? or Privacy.withheld?(filters, cells),
      coverage: Delivery.hook_coverage(filters)
    }
  end

  # The minimum group of a breakdown by team. A view for one person shows
  # all rows: the role rules decide who may see it.
  defp min_group(rows, %{person: person}, _people, _other) when is_binary(person),
    do: {rows, true}

  defp min_group(rows, filters, people, other),
    do: Privacy.breakdown(rows, people, other, Privacy.visible(filters))

  @doc """
  The team and the agent of each delivery and each resolved pull request
  in the filters, for all agents, as in `overview/1`, without duplicates.
  The minimum group counts these teams also without a session in the
  window (`Geared.Analytics.Privacy.cells/2`).
  """
  def delivery_teams(filters) do
    filters = Map.put(filters, :agent, nil)
    prs = merged_prs(filters) ++ direct_deliveries(filters) ++ linked_prs(filters, :resolved_at)
    team_pairs(prs, filters, session_teams(Enum.map(prs, & &1.session_id)))
  end

  defp team_pairs(prs, filters, owners),
    do: prs |> with_team(filters, owners) |> Enum.map(&{&1.team, &1.agent}) |> Enum.uniq()

  defp agent?(filters, row), do: is_nil(filters[:agent]) or row.agent == filters[:agent]

  defp numbers(team, deliveries, human_seconds, spend, idle, resolved, deploy_repos) do
    count = length(deliveries)
    autonomous = Enum.count(deliveries, &(&1.mode == :autonomous))
    deployed = Enum.filter(deliveries, &MapSet.member?(deploy_repos, &1.repo))

    {with_data, without_data} =
      deliveries
      |> Enum.map(& &1.repo)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.split_with(&MapSet.member?(deploy_repos, &1))

    hours = human_seconds / 3600
    merged = Enum.filter(resolved, &(&1.state == "merged"))
    checked = Enum.filter(merged, &(&1.surviving_lines && &1.additions && &1.additions > 0))
    rework_known = Enum.filter(merged, &(&1.commits_after_open != nil))

    sizes =
      for %{kind: :pull_request, additions: added, deletions: deleted} = d <- deliveries,
          d.mode != :autonomous and is_integer(added) and is_integer(deleted),
          do: added + deleted

    %{
      team: team,
      deliveries: count,
      direct: Enum.count(deliveries, &(&1.kind == :direct)),
      autonomous_deliveries: autonomous,
      human_hours: hours,
      spend: spend,
      ratio: if(count > autonomous and hours > 0, do: (count - autonomous) / hours),
      spend_per_delivery: if(count > 0 and spend > 0, do: spend / count),
      idle_share: if(spend > 0, do: idle / spend),
      median_size: Stats.quantile(sizes, 0.5),
      sized: length(sizes),
      survival:
        if(checked != [],
          do: Enum.sum_by(checked, & &1.surviving_lines) / Enum.sum_by(checked, & &1.additions)
        ),
      rework:
        if(rework_known != [],
          do: Enum.count(rework_known, &(&1.commits_after_open > 0)) / length(rework_known)
        ),
      rejected: if(resolved != [], do: (length(resolved) - length(merged)) / length(resolved)),
      escape:
        if(count > 0, do: Enum.count(deliveries, &Deployments.escaped?(&1, deploy_repos)) / count),
      escape_rules: %{production: length(deployed), merge: count - length(deployed)},
      production: %{
        deliveries: length(deployed),
        reached: Enum.count(deployed, & &1.reached_at),
        repos: with_data,
        repos_without: without_data
      }
    }
  end

  # The team of each session, from its OpenTelemetry rows. Hook rows can
  # come without a team, so the team always comes from here. The person is
  # the person of the rollups (`Geared.Rollups`): the OpenTelemetry person,
  # else the person of the hook rows (Cursor).
  defp session_teams(ids) do
    from(f in SessionFacts,
      where: f.session_id in ^Enum.uniq(ids),
      group_by: f.session_id,
      select:
        {f.session_id,
         %{team: max(f.otel_team), person: coalesce(max(f.otel_person), max(f.person))}}
    )
    |> Repo.all()
    |> Map.new()
  end

  # Merged pull requests with `merged_at` in the window and direct pushes
  # with the commit in the window, with the team and the mode of their
  # session.
  defp deliveries(delivered, filters, teams) do
    deliveries = with_team(delivered, filters, teams)
    modes = Geared.Analytics.Modes.of(Enum.map(deliveries, & &1.session_id))
    Enum.map(deliveries, &Map.put(&1, :mode, modes[&1.session_id]))
  end

  defp direct_deliveries(filters) do
    from(d in DirectDelivery,
      left_join: dp in "delivery_production",
      on: dp.repo == d.repo and dp.sha == d.sha,
      where: d.committed_at >= ^filters.since and d.committed_at < ^filters.until,
      select: %{
        repo: d.repo,
        session_id: d.session_id,
        agent: d.agent,
        reverted_at: d.reverted_at,
        checks: d.checks,
        reached_at: type(dp.reached_at, :utc_datetime),
        escape: dp.escape
      }
    )
    |> then(fn q ->
      if filters[:agent], do: where(q, [d], d.agent == ^filters.agent), else: q
    end)
    |> Repo.all()
    |> Enum.map(&Map.put(&1, :kind, :direct))
  end

  defp merged_prs(filters),
    do: filters |> linked_prs(:merged_at) |> Enum.map(&Map.put(&1, :kind, :pull_request))

  defp with_team(prs, filters, owners) do
    prs
    |> Enum.map(fn pr ->
      owner = owners[pr.session_id] || %{}
      Map.merge(pr, %{team: owner[:team], person: owner[:person]})
    end)
    |> Enum.filter(&team_allowed?(filters, &1.team))
    |> Enum.filter(&(is_nil(filters[:person]) or &1.person == filters[:person]))
  end

  # The linked pull requests of the window, each with the session and the
  # agent of its first link (`Geared.Outcomes.refresh_first_links/1`).
  defp linked_prs(filters, time_field) do
    query =
      from(p in PullRequest,
        left_join: dp in "delivery_production",
        on: dp.repo == p.repo and dp.sha == p.merge_commit_sha,
        where: not is_nil(p.first_linked_at),
        select: %{
          url: p.url,
          repo: p.repo,
          state: p.state,
          additions: p.additions,
          deletions: p.deletions,
          surviving_lines: p.surviving_lines,
          commits_after_open: p.commits_after_open,
          reverted_at: p.reverted_at,
          checks: p.merge_checks,
          reached_at: type(dp.reached_at, :utc_datetime),
          escape: dp.escape,
          session_id: p.first_session_id,
          agent: p.first_agent
        }
      )

    query =
      if filters[:agent], do: where(query, [p], p.first_agent == ^filters.agent), else: query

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
    |> Repo.all()
  end

  @doc "The spend of all model requests in the window, in USD, as in `overview/1`."
  def total_spend(filters), do: filters |> spend() |> Map.values() |> Enum.sum_by(& &1.spend)

  # The spend of each team, and the spend of sessions without a commit and
  # without a pull request link (`idle`). A research or operations session
  # is one of them, so idle spend is not waste by itself. A subagent thread
  # counts with the commits of its main session.
  defp spend(filters, group \\ "team") do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT #{group} AS key, coalesce(sum(cost), 0) AS spend,
        coalesce(sum(cost) FILTER (WHERE NOT delivered), 0) AS idle
      FROM rows WHERE requests > 0 GROUP BY #{group}
      """
    )
    |> Map.new(&{&1.key, &1})
  end

  @doc """
  The numbers of `overview/1` for each person in the filters, from the
  same functions, with `person` in place of `team`. There is one row for
  each person with a delivery, a resolved pull request, human time or
  spend, and one row with `person: nil` for the sessions without a person.
  The person of a delivery is the person of its session.

  The rows add up to `overview/1` for deliveries, human hours and spend.
  The ratios of the total are not the mean of the ratios of the people.
  The minimum group does not apply: the role rules decide who may see the
  rows (`Geared.Accounts.analytics_filters/3`). `human` is the result of
  `Geared.Analytics.Timing.human_seconds/1` for the window, when the caller
  has it already.
  """
  def by_person(filters, human \\ nil) do
    deploy_repos = Deployments.deploy_repos()
    delivered = merged_prs(filters) ++ direct_deliveries(filters)
    resolved = linked_prs(filters, :resolved_at)
    owners = session_teams(Enum.map(delivered ++ resolved, & &1.session_id))
    deliveries = delivered |> deliveries(filters, owners) |> Enum.group_by(& &1.person)
    resolved = resolved |> with_team(filters, owners) |> Enum.group_by(& &1.person)
    human = (human || Timing.human_seconds(filters)).people
    spend = spend(filters, "person")

    [Map.keys(human), Map.keys(spend), Map.keys(deliveries), Map.keys(resolved)]
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.map(fn person ->
      cost = Map.get(spend, person, %{spend: 0.0, idle: 0.0})

      person
      |> numbers(
        Map.get(deliveries, person, []),
        Map.get(human, person, 0.0),
        cost.spend,
        cost.idle,
        Map.get(resolved, person, []),
        deploy_repos
      )
      |> Map.delete(:team)
      |> Map.put(:person, person)
    end)
  end

  @doc "The windows `{since, until}` of the leverage map: the last `weeks` weeks, oldest first."
  def trail_windows(filters, weeks \\ 4) do
    for k <- (weeks - 1)..0//-1 do
      until = DateTime.add(filters.until, -k * 7 * 86_400)
      {DateTime.add(until, -7 * 86_400), until}
    end
  end

  @doc """
  Human hours and deliveries of each team for each of the last 4 weeks,
  oldest first, for the leverage map. `human` maps a window of
  `trail_windows/1` to its human seconds, when the caller has them already
  (`Geared.Analytics.Timing.human_seconds_windows/2`).
  """
  def leverage_trail(filters, human \\ %{}) do
    for {since, until} = key <- trail_windows(filters) do
      window = %{filters | since: since, until: until}
      {until, window |> trail_teams(human[key]) |> trail_min_group(window)}
    end
    |> Enum.flat_map(fn {until, teams} ->
      for {team, hours, deliveries} <- teams,
          do: %{team: team, until: until, hours: hours, deliveries: deliveries}
    end)
    |> Enum.group_by(& &1.team)
  end

  # The minimum group of the teams of one week: a small team has no dot,
  # and the small teams together get one when they are large enough.
  defp trail_min_group(teams, window) do
    rows = for {team, hours, deliveries} <- teams, do: %{team: team, h: hours, d: deliveries}

    other = fn small ->
      rows = Enum.filter(rows, &(&1.team in small))
      %{h: Enum.sum_by(rows, & &1.h), d: Enum.sum_by(rows, & &1.d)}
    end

    {rows, _total_shown?} = min_group(rows, window, Privacy.team_people(window), other)
    for %{h: hours, d: deliveries} = row <- rows, do: {row.team, hours, deliveries}
  end

  # The teams of `overview/1` for one window, with only the human hours and
  # the deliveries of interactive sessions.
  defp trail_teams(filters, human) do
    delivered = merged_prs(filters) ++ direct_deliveries(filters)
    owners = session_teams(Enum.map(delivered, & &1.session_id))
    deliveries = deliveries(delivered, filters, owners)
    human = human || Timing.human_seconds(filters)

    [Map.keys(human.teams), Map.keys(spend(filters)), Enum.map(deliveries, & &1.team)]
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.map(fn team ->
      {team, Map.get(human.teams, team, 0.0) / 3600,
       Enum.count(deliveries, &(&1.team == team and &1.mode != :autonomous))}
    end)
  end
end
