defmodule Geared.Analytics.Delivery do
  @moduledoc """
  What agent sessions delivered: commits, pull requests and merges. The data
  comes from OpenTelemetry (sessions, cost, the commit count), the agent
  hook (commits with SHA and repository, pull request URLs) and GitHub (the
  state of each pull request).

  Rules:

  - A session counts in a window when it has an event in the window. The
    agent and team filters apply to those events.
  - Repositories exist only for commits and pull requests that a hook
    reported. The hook keeps only GitHub repositories.
  - A session without hook rows can be a session without the hook. Hook
    coverage compares the sessions with an OpenTelemetry commit count with
    the sessions that also have a hook commit.
  - The cost of a session is split evenly across the repositories that it
    worked in (`Geared.Analytics.Query.split_cost/2`).
  - Codex cost is estimated from tokens and list prices. A model without a
    price has no cost: nil, never zero.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Outcomes.PullRequest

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
        stage("Sessions", ids, costs),
        stage("With a commit", committed, costs),
        stage("In a pull request", in_pr, costs),
        stage("In a merged pull request", merged, costs)
      ],
      repos: repos(commits, links, prs, costs),
      agents: agents(sessions, committed, links, prs, costs),
      lead_times: lead_times(sessions, commits, prs),
      coverage: coverage(filters, committed)
    }
  end

  defp stage(label, ids, costs) do
    priced = for id <- ids, c = costs[id], do: c
    %{label: label, sessions: Enum.count(ids), cost: if(priced != [], do: Enum.sum(priced))}
  end

  defp repos(commits, links, prs, costs) do
    pairs =
      Enum.map(commits, &{&1.session_id, &1.repo}) ++ Enum.map(links, &{&1.session_id, &1.repo})

    cost = split_cost(pairs, costs)

    pairs
    |> Enum.map(&elem(&1, 1))
    |> Enum.uniq()
    |> Enum.map(fn repo ->
      repo_prs = links |> Enum.filter(&(&1.repo == repo)) |> Enum.map(& &1.url) |> Enum.uniq()
      states = Enum.map(repo_prs, &(prs[&1] && prs[&1].state))

      %{
        repo: repo,
        sessions: pairs |> Enum.filter(&(elem(&1, 1) == repo)) |> Enum.uniq() |> length(),
        commits: commits |> Enum.filter(&(&1.repo == repo)) |> Enum.uniq_by(& &1.sha) |> length(),
        prs: length(repo_prs),
        merged: Enum.count(states, &(&1 == "merged")),
        merge_rate: merge_rate(states),
        cost: cost[repo]
      }
    end)
    |> Enum.sort_by(&{-&1.commits, -&1.prs})
  end

  defp agents(sessions, committed, links, prs, costs) do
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
    # Hook rows carry no person, so the session ties a commit to its person.
    committed =
      from(e in Event, where: e.kind == "commit", distinct: true, select: e.session_id)
      |> scope(Map.delete(filters, :person))
      |> person_sessions(filters)
      |> Repo.all()
      |> MapSet.new()

    coverage(filters, committed)
  end

  defp coverage(filters, committed) do
    with_otel_commits =
      from(p in MetricPoint,
        where: p.measure == "commits" and p.temporality == delta() and not is_nil(p.session_id),
        group_by: p.session_id,
        having: sum(p.value) > 0,
        select: p.session_id
      )
      |> scope(filters)
      |> Repo.all()

    %{
      otel_sessions: length(with_otel_commits),
      with_hook: Enum.count(with_otel_commits, &MapSet.member?(committed, &1))
    }
  end

  defp sessions(filters) do
    from(e in Event,
      where: not is_nil(e.kind) and not is_nil(e.session_id),
      group_by: e.session_id,
      select: {e.session_id, %{agent: max(e.agent), started: min(e.time)}}
    )
    |> scope(filters)
    |> Repo.all()
    |> Map.new()
  end

  defp commits(ids) do
    from(e in Event,
      where: e.kind == "commit" and e.session_id in ^ids,
      select: %{
        session_id: e.session_id,
        time: e.time,
        sha: fragment("?->>'sha'", e.data),
        repo: fragment("?->>'repo'", e.data)
      }
    )
    |> Repo.all()
  end

  defp links(ids) do
    from(e in Event,
      where: e.kind == "pull_request" and e.session_id in ^ids,
      distinct: true,
      select: %{
        session_id: e.session_id,
        url: fragment("?->>'url'", e.data),
        repo: fragment("?->>'repo'", e.data)
      }
    )
    |> Repo.all()
  end

  defp prs(urls) do
    from(p in PullRequest, where: p.url in ^Enum.uniq(urls))
    |> Repo.all()
    |> Map.new(&{&1.url, &1})
  end
end
