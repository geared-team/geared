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
    failed. `escaped` is the count of the escaped deliveries, and `escape`
    is that count divided by the deliveries, so the two always agree.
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
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.{Delivery, Stats, Timing}
  alias Geared.Outcomes.{Deployments, DirectDelivery, PullRequest}

  @doc """
  The numbers for one window: `total` and a list of `teams`. `human` is the
  result of `Geared.Analytics.Timing.human_seconds/1` for the window, when
  the caller has it already.

  When `human` also has `days`, a map from each UTC day of the window to
  its human seconds, `total.days` has one row for each of these days: the
  deliveries, the deliveries of interactive sessions, the escaped
  deliveries, the spend and the human hours of the day. The rows add up to
  the total. `Geared.Analytics.period/1` resamples them for the interval
  of a change. Without `days`, `total.days` is nil.
  """
  def overview(filters, human \\ nil) do
    deploy_repos = Deployments.deploy_repos()
    delivered = merged_prs(filters) ++ direct_deliveries(filters)
    resolved = linked_prs(filters, :resolved_at)
    teams = session_teams(Enum.map(delivered ++ resolved, & &1.session_id))
    deliveries = deliveries(delivered, filters, teams)
    human = human || Timing.human_seconds(filters)
    spend_rows = spend_rows(filters)
    spend = sum_spend(spend_rows)
    resolved = with_team(resolved, filters, teams)

    names =
      [Map.keys(human.teams), Map.keys(spend), Enum.map(deliveries, & &1.team)]
      |> Enum.concat()
      |> Enum.uniq()
      |> Enum.sort_by(&(&1 || "~"))

    team_rows =
      Enum.map(names, fn team ->
        cost = Map.get(spend, team, %{spend: 0.0, idle: 0.0})

        numbers(
          team,
          Enum.filter(deliveries, &(&1.team == team)),
          Map.get(human.teams, team, 0.0),
          cost.spend,
          cost.idle,
          Enum.filter(resolved, &(&1.team == team)),
          deploy_repos
        )
      end)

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

    days = human[:days] && days(human.days, deliveries, spend_rows, deploy_repos)

    %{
      total: Map.merge(total, %{days: days, repos: repos(deliveries, deploy_repos)}),
      teams: team_rows,
      coverage: Delivery.hook_coverage(filters)
    }
  end

  defp days(human_days, deliveries, spend_rows, deploy_repos) do
    by_day = Enum.group_by(deliveries, &DateTime.to_date(&1.at))

    spend =
      Enum.reduce(spend_rows, %{}, fn r, acc ->
        Map.update(acc, r.day, r.spend, &(&1 + r.spend))
      end)

    for {day, seconds} <- Enum.sort_by(human_days, &elem(&1, 0), Date) do
      delivered = Map.get(by_day, day, [])

      %{
        day: day,
        deliveries: length(delivered),
        interactive: Enum.count(delivered, &(&1.mode != :autonomous)),
        escaped: Enum.count(delivered, &Deployments.escaped?(&1, deploy_repos)),
        spend: Map.get(spend, day, 0.0),
        hours: seconds / 3600
      }
    end
  end

  # The deliveries of each repository, with the rule that decides there
  # whether a delivery was reverted or failed: the production rule for a
  # repository with production deployments, else the merge rule.
  defp repos(deliveries, deploy_repos) do
    deliveries
    |> Enum.group_by(& &1.repo)
    |> Enum.map(fn {repo, list} ->
      deployed = MapSet.member?(deploy_repos, repo)

      %{
        repo: repo,
        deliveries: length(list),
        direct: Enum.count(list, &(&1.kind == :direct)),
        deployed: deployed,
        reached: if(deployed, do: Enum.count(list, & &1.reached_at)),
        escaped: Enum.count(list, &Deployments.escaped?(&1, deploy_repos))
      }
    end)
    |> Enum.sort_by(&{not &1.deployed, -&1.deliveries, &1.repo})
  end

  defp numbers(team, deliveries, human_seconds, spend, idle, resolved, deploy_repos) do
    count = length(deliveries)
    escaped = Enum.count(deliveries, &Deployments.escaped?(&1, deploy_repos))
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
      interactive: count - autonomous,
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
      survival_checked: length(checked),
      rework:
        if(rework_known != [],
          do: Enum.count(rework_known, &(&1.commits_after_open > 0)) / length(rework_known)
        ),
      rejected: if(resolved != [], do: (length(resolved) - length(merged)) / length(resolved)),
      escaped: escaped,
      escape: if(count > 0, do: escaped / count),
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
        at: d.committed_at,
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
          at: p.merged_at,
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

  @doc """
  The spend of each person in the window, as `{person, spend}`, from the
  same rows as `total_spend/1`. The spend of sessions without a person has
  the person nil.
  """
  def spend_by_person(filters),
    do: for({person, s} <- spend(filters, "person"), do: {person, s.spend})

  defp spend(filters, group \\ "team"), do: filters |> spend_rows(group) |> sum_spend()

  # The spend of each team and UTC day, and the spend of sessions without a
  # commit and without a pull request link (`idle`). A research or
  # operations session is one of them, so idle spend is not waste by
  # itself. A subagent thread counts with the commits of its main session.
  # A row covers one hour or one UTC day, so its first event gives its day.
  defp spend_rows(filters, group \\ "team") do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT #{group} AS key, first::date AS day, coalesce(sum(cost), 0) AS spend,
        coalesce(sum(cost) FILTER (WHERE NOT delivered), 0) AS idle
      FROM rows WHERE requests > 0 GROUP BY 1, 2
      """
    )
  end

  defp sum_spend(rows) do
    rows
    |> Enum.group_by(& &1.key)
    |> Map.new(fn {key, rs} ->
      {key, %{spend: Enum.sum_by(rs, & &1.spend), idle: Enum.sum_by(rs, & &1.idle)}}
    end)
  end

  @doc """
  The numbers of `overview/1` for each person in the filters, from the
  same functions, with `person` in place of `team`. There is one row for
  each person with a delivery, a resolved pull request, human time or
  spend, and one row with `person: nil` for the sessions without a person.
  The person of a delivery is the person of its session.

  The rows add up to `overview/1` for deliveries, human hours and spend.
  The ratios of the total are not the mean of the ratios of the people.
  The role rules decide who may see the rows
  (`Geared.Accounts.analytics_filters/3`). `human` is the result of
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

  @doc """
  The row of `by_person/2` for a person with no delivery, human time or
  spend in the window, for example a person who only sent prompts.
  """
  def blank_person(person) do
    person
    |> numbers([], 0.0, 0.0, 0.0, [], MapSet.new())
    |> Map.delete(:team)
    |> Map.put(:person, person)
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
      {until, trail_teams(window, human[key])}
    end
    |> Enum.flat_map(fn {until, teams} ->
      for {team, hours, deliveries} <- teams,
          do: %{team: team, until: until, hours: hours, deliveries: deliveries}
    end)
    |> Enum.group_by(& &1.team)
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
