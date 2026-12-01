defmodule Geared.Analytics.Delivery do
  @moduledoc """
  How agent sessions turn into commits, pull requests and merges, and how
  long each step takes. The data comes from OpenTelemetry (sessions, cost,
  the commit count), the agent hook (commits with SHA and repository, pull
  request URLs) and GitHub (the state of each pull request).

  Rules:

  - A session counts in a window when it has an event in the window. The
    agent and team filters apply to those events.
  - The repository of a session: the repositories of its commits and pull
    requests that a hook reported. A session without them takes the
    repository where it started: the first session start or prompt hook
    row with a repository (`Geared.Ingest.Hook`). The hook keeps only
    GitHub repositories.
  - The cost split (`cost_split/1`) by repository and by agent ends with
    the Unassigned spend (`Geared.Analytics.Allocation`): the cost of the
    sessions without a repository or an agent. The cost of a session is its
    whole cost, also of the requests before the window, and it is split
    evenly across the repositories that it worked in
    (`Geared.Analytics.Query.split_cost/2`). The rows and Unassigned add up
    to the cost of all sessions of the window.
  - A session without hook rows can be a session without the hook. Hook
    coverage compares the sessions with an OpenTelemetry commit count with
    the sessions that also have a hook commit.
  - Codex cost is estimated from tokens and list prices. A model without a
    price has no cost: nil, never zero.
  - Lead time to production starts at the first agent commit of a merged
    pull request or a direct push of the sessions
    (`Geared.Outcomes.Deployments`): the first hook commit of a pull
    request, or the pushed commit. Only repositories with a successful
    production deployment have it.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.Event
  alias Geared.Analytics.Allocation
  alias Geared.Outcomes.{DirectDelivery, PullRequest}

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

    %{
      funnel: [
        stage(:all, "Sessions", ids, costs),
        stage(:committed, "With a commit", committed, costs),
        stage(:pull_request, "In a pull request", in_pr, costs),
        stage(:merged, "In a merged pull request", merged, costs)
      ],
      lead_times:
        sessions
        |> lead_times(commits, prs)
        |> Map.put(:to_production, to_production(deliveries(prs, ids)))
    }
  end

  @doc """
  The cost of the sessions of the window by repository and by agent, the
  spend page shows it. Returns `%{total, estimated, repos, agents}`:
  `total` is the cost of all sessions, `estimated` the part of it that is
  an estimate, and `repos` and `agents` are allocations
  (`Geared.Analytics.Allocation.split/4`) of rows with `name`, `sessions`,
  `cost` and `estimated`, the part of the cost that is an estimate. The
  rows have the highest cost first.
  """
  def cost_split(filters) do
    sessions = sessions(filters)
    ids = Map.keys(sessions)
    costs = session_costs(ids)
    estimates = Geared.Rollups.session_costs(ids, "estimated_cost")
    total = stage(:all, "Sessions", ids, costs).cost || 0.0
    {work, start} = session_repos(commits(ids), links(ids), starts(ids))
    pairs = work ++ start
    repo_cost = split_cost(pairs, costs)
    repo_estimate = split_cost(pairs, estimates)

    repos =
      for {repo, ps} <- Enum.group_by(pairs, &elem(&1, 1)),
          do: %{
            name: repo,
            sessions: length(ps),
            cost: repo_cost[repo],
            estimated: repo_estimate[repo]
          }

    agents =
      for {agent, ids} <- Enum.group_by(ids, &sessions[&1].agent) do
        %{
          name: agent,
          sessions: length(ids),
          cost: sum_cost(ids, costs),
          estimated: sum_cost(ids, estimates)
        }
      end

    split = fn rows ->
      rows
      |> Enum.sort_by(&{-(&1.cost || 0), &1.name})
      |> Allocation.split(total, & &1.name, & &1.cost)
    end

    %{
      total: total,
      estimated: sum_cost(ids, estimates),
      repos: split.(repos),
      agents: split.(agents)
    }
  end

  @doc """
  The sessions of a repository, for the sessions list: the sessions with
  a commit or a pull request link in `repo`, and the sessions without them
  that started in `repo`.
  """
  def repo_session_ids(filters, repo) do
    ids = filters |> sessions() |> Map.keys()
    {work, start} = session_repos(commits(ids), links(ids), starts(ids))
    for {id, r} <- work ++ start, r == repo, uniq: true, do: id
  end

  @doc """
  The repositories of the main sessions `ids` by the rule of this module,
  as `{session_id, repo}` pairs: the repositories of the commits and pull
  requests of a session, else the repository where it started. A session
  without them has no pair. The cost lines read them
  (`Geared.Analytics.CostLines`).
  """
  def session_repo_pairs(ids) do
    {work, start} = session_repos(commits(ids), links(ids), starts(ids))
    work ++ start
  end

  # The pairs `{session_id, repo}` of the work in a repository (commits and
  # pull request links), and of the start repository of the sessions
  # without work in a repository.
  defp session_repos(commits, links, starts) do
    work = Enum.uniq(for r <- commits ++ links, do: {r.session_id, r.repo})
    worked = MapSet.new(work, &elem(&1, 0))
    {work, for({id, repo} <- starts, not MapSet.member?(worked, id), do: {id, repo})}
  end

  defp stage(key, label, ids, costs),
    do: %{key: key, label: label, sessions: Enum.count(ids), cost: sum_cost(ids, costs)}

  # The cost of the sessions `ids`, nil when none has a cost.
  defp sum_cost(ids, costs) do
    priced = for id <- ids, c = costs[id], do: c
    if priced != [], do: Enum.sum(priced)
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
