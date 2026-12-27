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
  - The cost split (`cost_split/2`) by repository, agent or issue key ends
    with the Unassigned spend (`Geared.Analytics.Allocation`): the cost of
    the sessions without a repository, an agent or an issue key. The cost of a session is the
    cost of its requests in the window, as on every other page, and it is
    split evenly across the repositories that it worked in or the issue
    keys of its pull requests (`Geared.Analytics.Query.split_cost/2`). The rows and Unassigned add up
    to the cost of all sessions of the window, and the funnel starts with
    the same cost, so both match the spend of the answer.
  - A session without hook rows can be a session without the hook. Hook
    coverage compares the sessions with an OpenTelemetry commit count with
    the sessions that also have a hook commit.
  - Codex cost is estimated from tokens and list prices. A model without a
    price has no cost: nil, never zero.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.Event
  alias Geared.Analytics.Allocation
  alias Geared.Outcomes.PullRequest

  def delivery(filters) do
    sessions = sessions(filters)
    ids = Map.keys(sessions)
    costs = costs(sessions, :cost)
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
      lead_times: lead_times(sessions, commits, prs)
    }
  end

  @doc """
  The cost of the sessions of the window by `split`: "repo", "agent" or
  "issue". The spend page shows it. Returns `%{total, estimated,
  allocation}`: `total` is the cost of all sessions, `estimated` the part
  of it that is an estimate, and `allocation`
  (`Geared.Analytics.Allocation.split/4`) has rows with `name`,
  `sessions`, `cost` and `estimated`, the highest cost first. An issue row
  also has `prs` and `merged`, the agent pull requests of the key. The
  issue key of a session comes from its pull requests
  (`Geared.Analytics.Outcomes.session_issues/1`).
  """
  def cost_split(filters, split) do
    sessions = sessions(filters)
    ids = Map.keys(sessions)
    costs = costs(sessions, :cost)
    estimates = costs(sessions, :estimated)
    total = sum_cost(ids, costs) || 0.0
    {pairs, extra} = split_pairs(split, sessions, ids)
    cost = split_cost(pairs, costs)
    estimate = split_cost(pairs, estimates)

    rows =
      for {name, ps} <- Enum.group_by(pairs, &elem(&1, 1)) do
        Map.merge(Map.get(extra, name, %{}), %{
          name: name,
          sessions: length(ps),
          cost: cost[name],
          estimated: estimate[name]
        })
      end

    %{
      total: total,
      estimated: sum_cost(ids, estimates),
      allocation:
        rows
        |> Enum.sort_by(&{-(&1.cost || 0), &1.name})
        |> Allocation.split(total, & &1.name, & &1.cost)
    }
  end

  # The `{session_id, name}` pairs of a split, one for each session and
  # name, and the extra columns of each name.
  defp split_pairs("repo", _sessions, ids) do
    {work, start} = session_repos(commits(ids), links(ids), starts(ids))
    {work ++ start, %{}}
  end

  defp split_pairs("agent", sessions, ids),
    do: {for(id <- ids, do: {id, sessions[id].agent}), %{}}

  defp split_pairs("issue", _sessions, ids) do
    issues = Geared.Analytics.Outcomes.session_issues(ids)

    extra =
      for {key, is} <- Enum.group_by(issues, & &1.key), into: %{} do
        prs = Enum.uniq_by(is, & &1.url)
        {key, %{prs: length(prs), merged: Enum.count(prs, & &1.merged?)}}
      end

    {Enum.uniq(for i <- issues, do: {i.session_id, i.key}), extra}
  end

  @doc """
  The sessions of `name` in a split of `cost_split/2` (repo, agent or
  issue), for the sessions list. A repository has the sessions with a
  commit or a pull request link in it, and the sessions without them that
  started in it. Returns a map of each session to its part of the cost of
  `name`, as in `cost_split/2`: its cost split evenly across its names
  (nil without a cost).
  """
  def split_session_costs(filters, split, name) do
    sessions = sessions(filters)
    {pairs, _extra} = split_pairs(split, sessions, Map.keys(sessions))
    pairs = Enum.uniq(pairs)
    names = Enum.frequencies_by(pairs, &elem(&1, 0))
    costs = costs(sessions, :cost)
    for {id, ^name} <- pairs, into: %{}, do: {id, costs[id] && costs[id] / names[id]}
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

    # The same commit can come from two sessions: it counts from its first time.
    commit_time =
      Enum.reduce(commits, %{}, fn c, acc ->
        Map.update(acc, c.sha, c.time, &Enum.min([&1, c.time], DateTime))
      end)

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
  # The sessions with an event in the window, with the cost of their
  # requests in the window, the same rows as `Geared.Analytics.headline/1`.
  defp sessions(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT root, max(agent) FILTER (WHERE events > 0) AS agent,
        min(first) FILTER (WHERE events > 0) AS started,
        sum(cost) AS cost, sum(estimated_cost) AS estimated
      FROM rows GROUP BY root HAVING bool_or(events > 0)
      """
    )
    |> Map.new(
      &{&1.root,
       %{
         agent: &1.agent,
         started: DateTime.from_naive!(&1.started, "Etc/UTC"),
         cost: &1.cost,
         estimated: &1.estimated
       }}
    )
  end

  # The priced sessions and their cost or its estimated part.
  defp costs(sessions, key),
    do: for({id, %{^key => c}} <- sessions, c != nil, into: %{}, do: {id, c})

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

  @doc "The roots with a merged pull request on any thread, and the sessions with a commit."
  def session_outcomes(ids) do
    facts = from s in Geared.Activity.SessionFacts, where: s.session_id in ^ids
    first = Repo.aggregate(facts, :min, :first_at)
    committed = Repo.all(from s in facts, where: s.committed, select: s.session_id)

    delivered =
      if first do
        roots =
          from r in fragment("SELECT unnest(?::text[]) AS id", ^ids),
            select: %{id: r.id, root: r.id}

        threads =
          from s in Geared.Activity.SessionFacts,
            where: s.root in ^ids,
            select: %{id: s.session_id, root: s.root}

        sessions = union_all(roots, ^threads)

        Repo.all(
          from s in subquery(sessions),
            join: e in Event,
            on: e.session_id == s.id,
            join: p in PullRequest,
            on: p.url == fragment("?->>'url'", e.data),
            where: e.kind == "pull_request" and e.time >= ^first and p.state == "merged",
            distinct: true,
            select: s.root
        )
      else
        []
      end

    {MapSet.new(delivered), MapSet.new(committed)}
  end
end
