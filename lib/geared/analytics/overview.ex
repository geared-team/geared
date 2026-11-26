defmodule Geared.Analytics.Overview do
  @moduledoc """
  The three numbers of the home page, for one window, in total and by team.

  - Ratio: deliveries per hour of human attention.
  - Friction: agent spend per delivery, and the share of spend in sessions
    without a commit.
  - Slip: how much of the delivered code survives, how many pull requests
    needed rework, how many were closed without a merge, and the escape
    rate of the deliveries.

  Definitions:

  - A delivery is an agent pull request (linked through the hook) that was
    merged in the window, or an agent commit that reached the default
    branch in the window without a pull request
    (`Geared.Outcomes.Deployments`). The team of a delivery is the team of
    its first linked session, or of the session of the commit.
  - Ratio counts only the deliveries of interactive sessions. A delivery
    from an autonomous session (`Geared.Analytics.Modes`), a direct push
    included, had no person in its session, so it is in
    `autonomous_deliveries` and not in the ratio.
  - Escape has one rule for each repository. A repository with a
    successful production deployment uses the production rule: reverted
    after it reached production, or in a failed or rolled back deployment.
    The other repositories use the merge rule: reverted on the default
    branch, or the checks on the merge commit (or the pushed commit)
    failed.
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
  alias Geared.Activity.{Event, MetricPoint, SessionFacts}
  alias Geared.Analytics.Delivery
  alias Geared.Outcomes.{Deployments, DirectDelivery, PullRequest}

  @doc "The numbers for one window: `total` and a list of `teams`."
  def overview(filters) do
    deploy_repos = Deployments.deploy_repos()
    delivered = merged_prs(filters) ++ direct_deliveries(filters)
    resolved = linked_prs(filters, :resolved_at)
    estimated = Geared.Analytics.Attention.estimated_human_seconds(filters)
    teams = session_teams(Enum.map(delivered ++ resolved, & &1.session_id) ++ Map.keys(estimated))
    deliveries = deliveries(delivered, filters, teams)
    human = by_team(human_seconds(filters, teams, estimated))
    spend = by_team(spend(filters))
    idle = by_team(spend_without_commit(filters))
    resolved = with_team(resolved, filters, teams)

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
          Enum.filter(resolved, &(&1.team == team)),
          deploy_repos
        )
      end

    total =
      numbers(
        :total,
        deliveries,
        human |> Map.values() |> Enum.sum(),
        spend |> Map.values() |> Enum.sum(),
        idle |> Map.values() |> Enum.sum(),
        resolved,
        deploy_repos
      )

    %{total: total, teams: team_rows, coverage: Delivery.hook_coverage(filters)}
  end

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
  # come without a team, so the team always comes from here.
  defp session_teams(ids) do
    from(f in SessionFacts,
      where: f.session_id in ^Enum.uniq(ids),
      group_by: f.session_id,
      select: {f.session_id, %{team: max(f.otel_team), person: max(f.otel_person)}}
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
        left_join: dp in "delivery_production",
        on: dp.repo == p.repo and dp.sha == p.merge_commit_sha,
        select: %{
          url: p.url,
          repo: p.repo,
          state: p.state,
          additions: p.additions,
          surviving_lines: p.surviving_lines,
          commits_after_open: p.commits_after_open,
          reverted_at: p.reverted_at,
          checks: p.merge_checks,
          reached_at: type(dp.reached_at, :utc_datetime),
          escape: dp.escape,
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

  # Human time is measured where the agent reports it (Claude Code), and
  # estimated from turn ends and prompts for the other sessions.
  defp human_seconds(filters, owners, estimated) do
    measured =
      from(p in MetricPoint,
        where: p.measure == "human_seconds" and p.temporality == delta(),
        group_by: p.session_id,
        select: {p.session_id, max(team_sql(p.attributes)), sum(p.value)}
      )
      |> scope(filters)
      |> Repo.all()

    known = MapSet.new(measured, &elem(&1, 0))

    estimated =
      for {id, seconds} <- estimated,
          not MapSet.member?(known, id),
          owner = owners[id] || %{},
          is_nil(filters[:person]) or owner[:person] == filters[:person],
          team_allowed?(filters, owner[:team]),
          do: {owner[:team], seconds}

    (Enum.map(measured, fn {_id, team, s} -> {team, s} end) ++ estimated)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {team, values} -> {team, Enum.sum(values)} end)
  end

  @doc "The spend of all model requests in the window, in USD, as in `overview/1`."
  def total_spend(filters), do: filters |> spend() |> by_team() |> Map.values() |> Enum.sum()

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

  @doc """
  Human hours and deliveries of each team for each of the last `weeks`
  weeks, oldest first, for the leverage map.
  """
  def leverage_trail(filters, weeks \\ 4) do
    for k <- (weeks - 1)..0//-1 do
      until = DateTime.add(filters.until, -k * 7 * 86_400)
      window = %{filters | since: DateTime.add(until, -7 * 86_400), until: until}
      {until, overview(window).teams}
    end
    |> Enum.flat_map(fn {until, teams} ->
      for t <- teams,
          do: %{
            team: t.team,
            until: until,
            hours: t.human_hours,
            deliveries: t.deliveries - t.autonomous_deliveries
          }
    end)
    |> Enum.group_by(& &1.team)
  end

  @doc """
  Where the spend of the window went, in dollars: sessions with or without a
  commit, then pull requests by state, then the merged code that survives.
  The cost of a session is split evenly across its pull requests.
  """
  def spend_flow(filters) do
    costs =
      from(e in requests(filters),
        where: not is_nil(e.session_id),
        group_by: e.session_id,
        select: {e.session_id, sum(cost_sql(e.data))}
      )
      |> Repo.all()
      |> Map.new(fn {id, c} -> {id, c || 0.0} end)

    ids = Map.keys(costs)

    committed =
      from(e in Event,
        where: e.kind in ["commit", "pull_request"] and e.session_id in ^ids,
        distinct: true,
        select: e.session_id
      )
      |> Repo.all()
      |> MapSet.new()

    pairs =
      from(e in Event,
        where: e.kind == "pull_request" and e.session_id in ^ids,
        distinct: true,
        select: {e.session_id, fragment("?->>'url'", e.data)}
      )
      |> Repo.all()

    prs =
      from(p in PullRequest, where: p.url in ^Enum.map(pairs, &elem(&1, 1)))
      |> Repo.all()
      |> Map.new(&{&1.url, &1})

    by_url = split_cost(pairs, costs)

    state_cost = fn state ->
      by_url
      |> Enum.filter(fn {url, _} -> (prs[url] && prs[url].state) == state end)
      |> Enum.sum_by(&(elem(&1, 1) || 0.0))
    end

    merged = state_cost.("merged")
    merged_prs = for {url, %{state: "merged"}} <- prs, Map.has_key?(by_url, url), do: prs[url]
    checked = Enum.filter(merged_prs, &(&1.surviving_lines && &1.additions && &1.additions > 0))

    survival =
      if checked != [],
        do: Enum.sum_by(checked, & &1.surviving_lines) / Enum.sum_by(checked, & &1.additions)

    total = costs |> Map.values() |> Enum.sum()

    with_commit =
      costs |> Enum.filter(&MapSet.member?(committed, elem(&1, 0))) |> Enum.sum_by(&elem(&1, 1))

    in_pr = by_url |> Map.values() |> Enum.reject(&is_nil/1) |> Enum.sum()

    %{
      total: total,
      with_commit: with_commit,
      without_commit: total - with_commit,
      in_pr: in_pr,
      commit_no_pr: max(with_commit - in_pr, 0.0),
      merged: merged,
      closed: state_cost.("closed"),
      open: max(in_pr - merged - state_cost.("closed"), 0.0),
      surviving: if(survival, do: merged * survival),
      churned: if(survival, do: merged * (1 - survival))
    }
  end
end
