defmodule Geared.Analytics.Delivery do
  @moduledoc """
  What agent sessions delivered: commits, pull requests and merges. The data
  comes from OpenTelemetry (sessions, cost, the commit count), the agent
  hook (commits with SHA and repository, pull request URLs) and GitHub (the
  state of each pull request).

  Rules:

  - A session counts in a window when it has an event in the window. The
    agent and team filters apply to those events.
  - The repository of a session: the repositories of its commits and pull
    requests that a hook reported. A session without them takes the
    repository where it started: the first session start or prompt hook
    row with a repository (`Geared.Ingest.Hook`). The
    hook keeps only GitHub repositories. Each repository row says how many
    of its sessions come from each source.
  - The repository and agent tables end with the Unassigned spend
    (`Geared.Analytics.Allocation`): the cost of the sessions without a
    repository or an agent. The rows and Unassigned add up to the cost of
    all sessions.
  - A session without hook rows can be a session without the hook. Hook
    coverage compares the sessions with an OpenTelemetry commit count with
    the sessions that also have a hook commit.
  - The cost of a session is split evenly across the repositories that it
    worked in (`Geared.Analytics.Query.split_cost/2`).
  - Codex cost is estimated from tokens and list prices. A model without a
    price has no cost: nil, never zero.
  - A delivery is a merged pull request or a direct push of the sessions
    (`Geared.Outcomes.Deployments`). Production numbers exist only for
    repositories with a successful production deployment. Lead time to
    production starts at the first agent commit of the delivery: the
    first hook commit of a pull request, or the pushed commit.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.Event
  alias Geared.Analytics.Allocation
  alias Geared.Outcomes.{Deployments, DirectDelivery, PullRequest}

  def delivery(filters) do
    sessions = sessions(filters)
    ids = Map.keys(sessions)
    costs = session_costs(ids)
    commits = commits(ids)
    links = links(ids)
    prs = prs(Enum.map(links, & &1.url))
    merged_urls = for {url, %{state: "merged"}} <- prs, into: MapSet.new(), do: url

    committed = commits |> Enum.map(& &1.session_id) |> MapSet.new()
    in_pr = links |> Enum.map(& &1.session_id) |> MapSet.new()

    merged =
      for l <- links, MapSet.member?(merged_urls, l.url), into: MapSet.new(), do: l.session_id

    deliveries = deliveries(prs, ids)
    pairs = session_repos(commits, links, starts(ids))
    all = stage(:all, "Sessions", ids, costs)
    total = all.cost || 0.0

    %{
      funnel: [
        all,
        stage(:committed, "With a commit", committed, costs),
        stage(:pull_request, "In a pull request", in_pr, costs),
        stage(:merged, "In a merged pull request", merged, costs)
      ],
      repos: repos(pairs, commits, links, prs, costs, total),
      agents: agents(sessions, committed, links, prs, costs, total),
      lead_times:
        sessions |> lead_times(commits, prs) |> Map.put(:to_production, to_production(deliveries)),
      production: production(deliveries),
      coverage: coverage(filters, committed)
    }
  end

  @doc """
  The sessions of the repository row of `delivery/1`: the sessions with a
  commit or a pull request link in `repo`, and the sessions without them
  that started in `repo`.
  """
  def repo_session_ids(filters, repo) do
    ids = filters |> sessions() |> Map.keys()
    {work, start} = session_repos(commits(ids), links(ids), starts(ids))
    for {id, r} <- work ++ start, r == repo, uniq: true, do: id
  end

  # The pairs `{session_id, repo}` of the work in a repository (commits and
  # pull request links), and of the start repository of the sessions
  # without work in a repository.
  defp session_repos(commits, links, starts) do
    work = Enum.uniq(for r <- commits ++ links, do: {r.session_id, r.repo})
    worked = MapSet.new(work, &elem(&1, 0))
    {work, for({id, repo} <- starts, not MapSet.member?(worked, id), do: {id, repo})}
  end

  defp stage(key, label, ids, costs) do
    priced = for id <- ids, c = costs[id], do: c

    %{
      key: key,
      label: label,
      sessions: Enum.count(ids),
      cost: if(priced != [], do: Enum.sum(priced))
    }
  end

  defp repos({work, start}, commits, links, prs, costs, total) do
    pairs = work ++ start
    cost = split_cost(pairs, costs)
    count = fn list, repo -> Enum.count(list, &(elem(&1, 1) == repo)) end

    pairs
    |> Enum.map(&elem(&1, 1))
    |> Enum.uniq()
    |> Enum.map(fn repo ->
      repo_prs = links |> Enum.filter(&(&1.repo == repo)) |> Enum.map(& &1.url) |> Enum.uniq()
      states = Enum.map(repo_prs, &(prs[&1] && prs[&1].state))

      %{
        repo: repo,
        sessions: count.(pairs, repo),
        from_work: count.(work, repo),
        from_start: count.(start, repo),
        commits: commits |> Enum.filter(&(&1.repo == repo)) |> Enum.uniq_by(& &1.sha) |> length(),
        prs: length(repo_prs),
        merged: Enum.count(states, &(&1 == "merged")),
        merge_rate: merge_rate(states),
        cost: cost[repo]
      }
    end)
    |> Enum.sort_by(&{-&1.commits, -&1.prs, -&1.sessions})
    |> Allocation.split(total, & &1.repo, & &1.cost)
  end

  defp agents(sessions, committed, links, prs, costs, total) do
    sessions
    |> Enum.group_by(fn {_id, s} -> s.agent end, fn {id, _s} -> id end)
    |> Enum.map(fn {agent, ids} ->
      set = MapSet.new(ids)
      urls = for l <- links, MapSet.member?(set, l.session_id), uniq: true, do: l.url
      states = Enum.map(urls, &(prs[&1] && prs[&1].state))
      priced = for id <- ids, c = costs[id], do: c

      %{
        agent: agent,
        sessions: length(ids),
        committed: Enum.count(ids, &MapSet.member?(committed, &1)),
        prs: length(urls),
        merged: Enum.count(states, &(&1 == "merged")),
        merge_rate: merge_rate(states),
        cost: if(priced != [], do: Enum.sum(priced))
      }
    end)
    |> Enum.sort_by(&(-&1.sessions))
    |> Allocation.split(total, & &1.agent, & &1.cost)
  end

  # Merged divided by merged or closed. Open and not synced pull requests
  # are not in the rate.
  defp merge_rate(states) do
    merged = Enum.count(states, &(&1 == "merged"))
    resolved = merged + Enum.count(states, &(&1 == "closed"))
    if resolved > 0, do: merged / resolved
  end

  # Median hours for three steps: session start to its first commit, the
  # first agent commit of a pull request to the pull request, and the pull
  # request to its merge.
  defp lead_times(sessions, commits, prs) do
    first_commit =
      commits |> Enum.group_by(& &1.session_id) |> Map.new(fn {s, cs} -> {s, min_time(cs)} end)

    commit_time = Map.new(commits, &{&1.sha, &1.time})

    to_commit =
      for {id, t} <- first_commit, s = sessions[id], do: hours(s.started, t)

    to_pr =
      for {_url, pr} <- prs,
          times = for(sha <- pr.commit_shas, t = commit_time[sha], do: t),
          times != [] and pr.opened_at != nil,
          do: hours(Enum.min(times, DateTime), pr.opened_at)

    to_merge =
      for {_url, %{merged_at: %DateTime{} = merged} = pr} <- prs, do: hours(pr.opened_at, merged)

    %{
      to_first_commit: median(to_commit),
      commit_to_pr: median(to_pr),
      pr_to_merge: median(to_merge)
    }
  end

  # Merged pull requests and direct pushes, with their production result
  # and the time of their first agent commit.
  defp deliveries(prs, ids) do
    merged_prs = for {_url, %{state: "merged"} = pr} <- prs, do: pr
    times = commit_times(Enum.flat_map(merged_prs, & &1.commit_shas))

    merged =
      for pr <- merged_prs do
        %{
          repo: pr.repo,
          sha: pr.merge_commit_sha,
          direct: false,
          reverted_at: pr.reverted_at,
          checks: pr.merge_checks,
          first_commit:
            pr.commit_shas
            |> Enum.flat_map(&List.wrap(times[&1]))
            |> Enum.min(DateTime, fn -> nil end)
        }
      end

    direct =
      from(d in DirectDelivery,
        where: d.session_id in ^ids,
        select: %{
          repo: d.repo,
          sha: d.sha,
          direct: true,
          reverted_at: d.reverted_at,
          checks: d.checks,
          first_commit: d.committed_at
        }
      )
      |> Repo.all()

    all = merged ++ direct

    production =
      from(p in "delivery_production",
        where: p.sha in ^for(d <- all, d.sha, do: d.sha),
        select:
          {{p.repo, p.sha}, %{reached_at: type(p.reached_at, :utc_datetime), escape: p.escape}}
      )
      |> Repo.all()
      |> Map.new()

    Enum.map(
      all,
      &Map.merge(&1, production[{&1.repo, &1.sha}] || %{reached_at: nil, escape: nil})
    )
  end

  # The time of the first hook row of each commit SHA.
  defp commit_times(shas) do
    from(e in Event,
      where: e.kind == "commit" and fragment("?->>'sha'", e.data) in ^Enum.uniq(shas),
      group_by: fragment("?->>'sha'", e.data),
      select: {fragment("?->>'sha'", e.data), min(e.time)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp to_production(deliveries) do
    median(
      for %{reached_at: %DateTime{} = r, first_commit: %DateTime{} = f} <- deliveries,
          do: hours(f, r)
    )
  end

  # Deliveries by repository, with the rule that decides escape there.
  defp production(deliveries) do
    deploy_repos = Deployments.deploy_repos()

    deliveries
    |> Enum.group_by(& &1.repo)
    |> Enum.map(fn {repo, list} ->
      deployed = MapSet.member?(deploy_repos, repo)

      %{
        repo: repo,
        deliveries: length(list),
        direct: Enum.count(list, & &1.direct),
        deployed: deployed,
        reached: if(deployed, do: Enum.count(list, & &1.reached_at)),
        escaped: Enum.count(list, &Deployments.escaped?(&1, deploy_repos))
      }
    end)
    |> Enum.sort_by(&{not &1.deployed, -&1.deliveries})
  end

  defp min_time(rows), do: rows |> Enum.map(& &1.time) |> Enum.min(DateTime)
  defp hours(from, to), do: max(DateTime.diff(to, from), 0) / 3600

  defp median([]), do: nil

  defp median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1,
      do: Enum.at(sorted, mid),
      else: (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
  end

  @doc """
  Claude Code sessions with an OpenTelemetry commit count, and how many of
  them also sent a hook commit. Codex reports no commit count, so coverage
  is for Claude Code only.
  """
  def hook_coverage(filters) do
    [c] =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT count(*) AS otel_sessions, count(*) FILTER (WHERE commits > 0) AS with_hook FROM (
          SELECT session_id, sum(commits) AS commits FROM rows
          GROUP BY session_id HAVING sum(m_commits) > 0
        ) s
        """
      )

    c
  end

  # The sessions with an OpenTelemetry commit count in the window, and how
  # many of them sent a hook commit at any time.
  defp coverage(filters, committed) do
    with_otel_commits =
      Rollups.all(
        "session_hours",
        filters,
        "SELECT session_id FROM rows GROUP BY session_id HAVING sum(m_commits) > 0"
      )
      |> Enum.map(& &1.session_id)

    %{
      otel_sessions: length(with_otel_commits),
      with_hook: Enum.count(with_otel_commits, &MapSet.member?(committed, &1))
    }
  end

  # The sessions with a row in the window. A subagent thread is part of its
  # main session.
  defp sessions(filters) do
    Rollups.all(
      "session_hours",
      filters,
      "SELECT root, max(agent) AS agent, min(first) AS started FROM rows WHERE events > 0 GROUP BY root"
    )
    |> Map.new(
      &{&1.root, %{agent: &1.agent, started: DateTime.from_naive!(&1.started, "Etc/UTC")}}
    )
  end

  defp commits(ids) do
    from(e in Event,
      where: e.kind == "commit",
      select: %{
        session_id: e.session_id,
        time: e.time,
        sha: fragment("?->>'sha'", e.data),
        repo: fragment("?->>'repo'", e.data)
      }
    )
    |> of_sessions(ids)
    |> Repo.all()
  end

  # The repository where each session started: the first session start or
  # prompt row with a repository. The kinds let the query use the index on
  # kind and session.
  defp starts(ids) do
    from(e in Event,
      where:
        e.source == "hook" and e.kind in ["session_config", "turn_start"] and
          not is_nil(fragment("?->>'repo'", e.data)),
      distinct: e.session_id,
      order_by: [e.session_id, e.time],
      select: {e.session_id, fragment("?->>'repo'", e.data)}
    )
    |> of_sessions(ids)
    |> Repo.all()
  end

  defp links(ids) do
    from(e in Event,
      where: e.kind == "pull_request",
      distinct: true,
      select: %{
        session_id: e.session_id,
        url: fragment("?->>'url'", e.data),
        repo: fragment("?->>'repo'", e.data)
      }
    )
    |> of_sessions(ids)
    |> Repo.all()
  end

  defp prs(urls) do
    from(p in PullRequest, where: p.url in ^Enum.uniq(urls))
    |> Repo.all()
    |> Map.new(&{&1.url, &1})
  end
end
