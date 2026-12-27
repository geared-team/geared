defmodule Geared.Analytics.Outcomes do
  @moduledoc """
  Pull request outcomes for the delivery page.

  Rules:

  - An agent pull request counts in a window when its first link (the time
    that the agent created it, or the time of the agent commit) is in the
    window. The agent and team filters apply to the links.
  - The human baseline is the human pull requests (no agent session is
    linked) that were opened in the window, in the repositories of the
    agent pull requests of the window. So a team sees only the
    repositories of its own agent pull requests.
  - `metrics/2` gives the same numbers for agent and human pull requests.
    A share without pull requests to count is nil.
  - Merge rate is merged pull requests divided by pull requests that are
    merged or closed. Open pull requests are not in the rate.
  - The cost of a session is split evenly across the pull requests that
    it is linked to (`Geared.Analytics.Query.split_cost/2`).
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event
  alias Geared.Outcomes.PullRequest

  def outcomes(filters, urls \\ nil) do
    %{links: links, pairs: pairs, costs: costs, prs: prs} = agent_links(filters, urls)
    cost = split_cost(pairs, costs)
    counts = pairs |> Enum.uniq() |> Enum.frequencies_by(&elem(&1, 0))

    rows =
      links
      |> Enum.group_by(& &1.url)
      |> Enum.map(fn {url, ls} ->
        %{
          url: url,
          repo: hd(ls).repo,
          number: hd(ls).number,
          agent: ls |> Enum.map(& &1.agent) |> Enum.find(& &1),
          sessions: ls |> Enum.map(& &1.session_id) |> Enum.uniq(),
          linked_at: ls |> Enum.map(& &1.time) |> Enum.min(DateTime),
          cost: cost[url],
          pr_counts: Map.take(counts, Enum.map(ls, & &1.session_id)),
          pr: prs[url]
        }
      end)
      |> Enum.sort_by(& &1.linked_at, {:desc, DateTime})

    agent_prs = for r <- rows, r.pr, do: r.pr
    humans = human_prs(filters, rows |> Enum.map(& &1.repo) |> Enum.uniq())

    %{
      rows: rows,
      not_synced: length(rows) - length(agent_prs),
      agent: metrics(agent_prs),
      human: metrics(humans)
    }
  end

  @doc "Each linked session and its model costs, allocated across all its pull requests."
  def cost_breakdown(row) do
    lines =
      for line <- Geared.Rollups.session_model_costs(row.sessions) do
        %{line | cost: line.cost && line.cost / Map.fetch!(row.pr_counts, line.id)}
      end

    by_session = Enum.group_by(lines, & &1.id)

    sessions =
      for id <- row.sessions do
        parts = Map.get(by_session, id, [])

        %{
          id: id,
          prs: Map.fetch!(row.pr_counts, id),
          cost: priced_total(parts),
          lines: Enum.sort_by(parts, &{&1.agent, &1.model})
        }
      end

    %{
      row: row,
      sessions: Enum.sort_by(sessions, &{-(&1.cost || 0), &1.id}),
      agents: totals(lines, :agent),
      models: totals(lines, :model)
    }
  end

  defp totals(lines, dimension) do
    lines
    |> Enum.group_by(&Map.fetch!(&1, dimension))
    |> Enum.map(fn {name, parts} -> %{name: name, cost: priced_total(parts)} end)
    |> Enum.sort_by(&{-(&1.cost || 0), &1.name})
  end

  defp priced_total(lines) do
    costs = for line <- lines, line.cost, do: line.cost
    if costs != [], do: Enum.sum(costs)
  end

  # The agent pull requests with a link in the window, or the pull requests
  # of `urls`: every link of them (`links`), the `{session, url}` pairs, the
  # cost of each linked session and the synced pull requests by URL.
  defp agent_links(filters, nil) do
    from(e in Event, where: e.kind == "pull_request", select: fragment("?->>'url'", e.data))
    |> scope(filters)
    |> Repo.all()
    |> then(&agent_links(filters, &1))
  end

  # The cost of a session splits across all of its pull requests, also the
  # ones outside `urls`, so a window never gets the share of another one.
  defp agent_links(_filters, urls) do
    urls = Enum.uniq(urls)
    in_window = MapSet.new(urls)
    session_links = links_of(urls)
    links = Enum.filter(session_links, &MapSet.member?(in_window, &1.url))

    prs =
      from(p in PullRequest, where: p.url in ^urls)
      |> Repo.all()
      |> Map.new(&{&1.url, &1})

    %{
      links: links,
      pairs: Enum.map(session_links, &{&1.session_id, &1.url}),
      costs: session_costs(Enum.map(links, & &1.session_id)),
      prs: prs
    }
  end

  @doc """
  The agent pull requests merged in the window, as Delivered counts them
  (`Geared.Analytics.Overview.delivery_rows/1`), for the charts of each
  merged change. Each change has the fields of a delivery row, `cost`
  (the split cost of its sessions, nil without a priced session),
  `sessions` and `local`, the merge time in the dashboard time zone.

  `sessions` is the priced sessions of the change, as `%{id, prs}`: `prs`
  is the count of all the pull requests that the session links to, open
  and closed ones too. The cost of each of these sessions splits across
  its `prs` pull requests (`Geared.Analytics.Query.split_cost/2`), so a
  session with many pull requests makes each of its changes cheaper. An
  unpriced session splits no cost, so it is not in the list.
  """
  def merged(filters) do
    rows = Geared.Analytics.Overview.delivery_rows(filters)
    %{pairs: pairs, costs: costs} = agent_links(filters, Enum.map(rows, & &1.url))
    cost = split_cost(pairs, costs)
    sessions = priced_sessions(pairs, costs)
    local = rows |> Enum.map(& &1.at) |> Geared.Analytics.local_times()

    for {row, at} <- Enum.zip(rows, local) do
      Map.merge(row, %{cost: cost[row.url], sessions: Map.get(sessions, row.url, []), local: at})
    end
  end

  # For each URL, its priced sessions with their pull request counts, from
  # the same `{session, url}` pairs and costs as `split_cost/2`.
  defp priced_sessions(pairs, costs) do
    pairs = Enum.uniq(pairs)
    per_session = Enum.frequencies_by(pairs, &elem(&1, 0))

    for {session, url} <- pairs, costs[session], reduce: %{} do
      acc ->
        Map.update(
          acc,
          url,
          [%{id: session, prs: per_session[session]}],
          &[%{id: session, prs: per_session[session]} | &1]
        )
    end
  end

  @doc """
  The agent and human numbers of the pull requests merged in the window,
  for the change comparison. Both sides count pull requests by
  `merged_at`, not by the time they opened. The human side has the
  repositories of the agent side. The person of a link comes from its
  session, as in the overview.
  """
  def baseline(filters) do
    in_window = &where(&1, [p], p.merged_at >= ^filters.since and p.merged_at < ^filters.until)

    # No link of a pull request is older than its first link
    # (`Geared.Outcomes.refresh_first_links/1`), so the links start at the
    # first link of the pull requests of the window. Without a first link,
    # no pull request of the window has a link. The time is a parameter, so
    # the planner knows the range.
    first = PullRequest |> in_window.() |> select([p], min(p.first_linked_at)) |> Repo.one()
    first = first || filters.until

    links =
      from(e in Event,
        where: e.kind == "pull_request" and e.time >= ^first,
        where: fragment("?->>'url'", e.data) == parent_as(:pr).url,
        select: 1
      )
      |> access(Map.delete(filters, :person))
      |> person_sessions(filters)

    merged = &(&1 |> in_window.() |> Repo.all())

    agent = merged.(from(p in PullRequest, as: :pr, where: exists(subquery(links))))
    repos = agent |> Enum.map(& &1.repo) |> Enum.uniq()
    human = merged.(from(p in PullRequest, where: p.author_kind == "human" and p.repo in ^repos))

    %{agent: metrics(agent), human: metrics(human)}
  end

  defp human_prs(_filters, []), do: []

  defp human_prs(filters, repos) do
    from(p in PullRequest,
      where: p.author_kind == "human" and p.repo in ^repos,
      where: p.opened_at >= ^filters.since and p.opened_at < ^filters.until
    )
    |> Repo.all()
  end

  @doc """
  The outcome numbers of a list of pull requests. Agent and human pull
  requests get the same rules. Review rounds are commits after the pull
  request opened.
  """
  def metrics(prs) do
    merged = Enum.filter(prs, &(&1.state == "merged"))
    reviewed = Enum.filter(prs, &(&1.reviews != nil))

    %{
      prs: length(prs),
      merged: length(merged),
      merge_rate:
        share(Enum.filter(prs, &(&1.state in ["merged", "closed"])), &(&1.state == "merged")),
      median_hours_to_merge: merged |> Enum.map(&hours(&1.opened_at, &1.merged_at)) |> median(),
      commits_after_open:
        for(pr <- prs, pr.commits_after_open, do: pr.commits_after_open) |> mean(),
      reviewed: length(reviewed),
      reviews_per_pr: reviewed |> Enum.map(& &1.reviews) |> mean(),
      median_hours_to_first_review:
        for(pr <- reviewed, pr.first_review_at, do: hours(pr.opened_at, pr.first_review_at))
        |> median(),
      changes_requested: share(reviewed, &((&1.changes_requested || 0) > 0))
    }
  end

  defp share([], _pred), do: nil
  defp share(items, pred), do: Enum.count(items, pred) / length(items)

  defp hours(from, to), do: DateTime.diff(to, from) / 3600

  defp mean([]), do: nil
  defp mean(values), do: Enum.sum(values) / length(values)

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
  The issue keys of the agent pull requests of the sessions `ids`: one
  `%{session_id, key, url, merged?}` for each session, pull request and
  key. A session without a pull request with an issue key has none. The
  cost lines (`Geared.Analytics.CostLines`) and the spend split by issue
  (`Geared.Analytics.Delivery.cost_split/2`) read them.
  """
  def session_issues(ids) do
    links =
      from(e in Event,
        where: e.kind == "pull_request",
        distinct: true,
        select: {e.session_id, fragment("?->>'url'", e.data)}
      )
      |> of_sessions(ids)
      |> Repo.all()

    prs =
      from(p in PullRequest, where: p.url in ^Enum.map(links, &elem(&1, 1)))
      |> Repo.all()
      |> Map.new(&{&1.url, &1})

    for {session, url} <- links, key <- keys(prs[url]), uniq: true do
      %{session_id: session, key: key, url: url, merged?: prs[url].state == "merged"}
    end
  end

  defp keys(%PullRequest{issue_keys: [_ | _] = keys}), do: keys
  defp keys(_pr), do: []

  # The links of the sessions linked to `urls`, one for each session and
  # pull request.
  defp links_of(urls) do
    sessions =
      from(e in Event,
        where: e.kind == "pull_request" and fragment("?->>'url'", e.data) in ^urls,
        select: e.session_id
      )

    from(e in Event,
      where: e.kind == "pull_request" and e.session_id in subquery(sessions),
      group_by: [e.session_id, fragment("?->>'url'", e.data)],
      select: %{
        session_id: e.session_id,
        url: fragment("?->>'url'", e.data),
        repo: max(fragment("?->>'repo'", e.data)),
        number: max(fragment("(?->>'number')::int", e.data)),
        agent: max(e.agent),
        time: min(e.time)
      }
    )
    |> Repo.all()
  end
end
