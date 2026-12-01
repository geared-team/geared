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
  - The cost of a session is split evenly across the pull requests, or the
    issue keys, that it is linked to (`Geared.Analytics.Query.split_cost/2`).
  - Code survival is the share of added lines that are still in the
    default branch, for merged pull requests that Geared checked.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event
  alias Geared.Outcomes.PullRequest

  def outcomes(filters) do
    %{links: links, pairs: pairs, costs: costs, prs: prs} = agent_links(filters)
    cost = split_cost(pairs, costs)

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
          pr: prs[url]
        }
      end)
      |> Enum.sort_by(& &1.linked_at, {:desc, DateTime})

    agent_prs = for r <- rows, r.pr, do: r.pr
    humans = human_prs(filters, rows |> Enum.map(& &1.repo) |> Enum.uniq())
    survival = survival_by_pr(Enum.map(agent_prs ++ humans, & &1.id))
    agent = metrics(agent_prs, survival)

    rows
    |> summary(agent)
    |> Map.merge(%{agent: agent, human: metrics(humans, survival)})
  end

  @doc """
  The spend by issue key (`issues/4`) of the agent pull requests of the
  window, by the rule of `outcomes/1`. The spend page shows it.
  """
  def spend_by_issue(filters) do
    %{pairs: pairs, costs: costs, prs: prs} = agent_links(filters)
    ids = pairs |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    issues(pairs, prs, costs, Geared.Rollups.session_costs(ids, "estimated_cost"))
  end

  # The agent pull requests with a link in the window: every link of them
  # (`links`), the `{session, url}` pairs, the cost of each linked session
  # and the synced pull requests by URL.
  defp agent_links(filters) do
    in_window =
      from(e in Event, where: e.kind == "pull_request", select: fragment("?->>'url'", e.data))
      |> scope(filters)
      |> Repo.all()
      |> MapSet.new()

    links = Enum.filter(links(), &MapSet.member?(in_window, &1.url))

    prs =
      from(p in PullRequest, where: p.url in ^MapSet.to_list(in_window))
      |> Repo.all()
      |> Map.new(&{&1.url, &1})

    %{
      links: links,
      pairs: Enum.map(links, &{&1.session_id, &1.url}),
      costs: session_costs(Enum.map(links, & &1.session_id)),
      prs: prs
    }
  end

  @doc """
  The agent and human numbers for the Slip answer. Slip counts pull
  requests merged in the window, so both sides here count pull requests
  by `merged_at`, not by the time they opened. The human side has the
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

  defp survival_by_pr(ids) do
    from(s in "pull_request_survival",
      where: s.pull_request_id in ^ids,
      select: {s.pull_request_id, {s.age_days, s.surviving_lines}}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp summary(rows, agent) do
    synced = for r <- rows, r.pr, do: r.pr
    checked = Enum.filter(synced, &checked?/1)

    %{
      rows: rows,
      opened: length(rows),
      not_synced: length(rows) - length(synced),
      merged: agent.merged,
      closed: Enum.count(synced, &(&1.state == "closed")),
      open: Enum.count(synced, &(&1.state == "open")),
      merge_rate: agent.merge_rate,
      median_hours_to_merge: agent.median_hours_to_merge,
      survival: agent.survival,
      survival_checked: length(checked),
      reviews: synced |> busiest_reviewer() |> Map.merge(review_numbers(agent)),
      survival_median_age_days:
        for(
          pr <- checked,
          pr.survival_checked_at,
          do: DateTime.diff(pr.survival_checked_at, pr.merged_at) / 86_400
        )
        |> median()
    }
  end

  defp review_numbers(m) do
    %{
      prs: m.reviewed,
      per_pr: m.reviews_per_pr,
      median_hours_to_first: m.median_hours_to_first_review,
      changes_requested: m.changes_requested
    }
  end

  # How much of the review load falls on one reviewer.
  defp busiest_reviewer(prs) do
    reviewed = Enum.filter(prs, &(&1.reviews != nil))
    counts = reviewed |> Enum.flat_map(& &1.reviewers) |> Enum.frequencies()
    {top, top_count} = Enum.max_by(counts, &elem(&1, 1), fn -> {nil, 0} end)

    %{
      top_reviewer: top,
      top_share: if(reviewed != [], do: top_count / length(reviewed))
    }
  end

  @doc """
  The outcome numbers of a list of pull requests. Agent and human pull
  requests get the same rules. `survival` maps a pull request ID to its
  `{age_days, surviving_lines}` measures.

  - Review rounds are commits after the pull request opened.
  - Reverts and merge check failures are shares of merged pull requests.
    The merge check share counts only merged pull requests with a check
    result.
  - Test files, CI failures and rubber stamps are shares of the pull
    requests where Geared knows the fact. A rubber stamp is a share of
    approved pull requests, and a CI failure a share of pull requests with
    check runs.
  """
  def metrics(prs, survival \\ %{}) do
    merged = Enum.filter(prs, &(&1.state == "merged"))
    reviewed = Enum.filter(prs, &(&1.reviews != nil))
    checked = Enum.filter(merged, &checked?/1)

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
      changes_requested: share(reviewed, &((&1.changes_requested || 0) > 0)),
      reverted: share(merged, &(&1.reverted_at != nil)),
      merge_checks_failed:
        merged
        |> Enum.filter(&(&1.merge_checks in ["success", "failure"]))
        |> share(&(&1.merge_checks == "failure")),
      survival:
        if(checked != [],
          do: Enum.sum_by(checked, & &1.surviving_lines) / Enum.sum_by(checked, & &1.additions)
        ),
      survival_by_age: survival_by_age(merged, survival),
      test_files: known_share(prs, & &1.test_files),
      ci_failed: known_share(prs, & &1.ci_failed),
      rubber_stamp: known_share(prs, & &1.rubber_stamp)
    }
  end

  defp checked?(pr),
    do: pr.state == "merged" and pr.surviving_lines != nil and (pr.additions || 0) > 0

  defp survival_by_age(merged, survival) do
    for pr <- merged, (pr.additions || 0) > 0, {age, lines} <- Map.get(survival, pr.id, []) do
      {age, lines, pr.additions}
    end
    |> Enum.group_by(&elem(&1, 0))
    |> Map.new(fn {age, measures} ->
      {age, Enum.sum_by(measures, &elem(&1, 1)) / Enum.sum_by(measures, &elem(&1, 2))}
    end)
  end

  defp known_share(prs, fact) do
    prs |> Enum.reject(&is_nil(fact.(&1))) |> share(fact)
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
  Spend and pull requests for each issue key. `pairs` are the
  `{session_id, url}` links, `prs` maps a URL to its pull request, and
  `session_costs` maps a session to its cost. The cost of a session is
  split evenly across the issue keys of its pull requests. A pull request
  without a key, or without GitHub data, counts under the key nil. So the
  sum over all keys is the cost of the linked sessions, as for the cost of
  each pull request. `estimates` maps a session to the part of its cost
  that is an estimate, and splits the same way.
  """
  def issues(pairs, prs, session_costs, estimates \\ %{}) do
    keyed =
      for {session, url} <- Enum.uniq(pairs), key <- keys(prs[url]), do: {session, url, key}

    key_pairs = Enum.map(keyed, fn {s, _url, key} -> {s, key} end)
    cost = split_cost(key_pairs, session_costs)
    estimated = split_cost(key_pairs, estimates)

    keyed
    |> Enum.group_by(&elem(&1, 2), &elem(&1, 1))
    |> Enum.map(fn {key, urls} ->
      urls = Enum.uniq(urls)

      %{
        key: key,
        prs: length(urls),
        merged: Enum.count(urls, &(prs[&1] && prs[&1].state == "merged")),
        cost: cost[key],
        estimated: estimated[key]
      }
    end)
    |> Enum.sort_by(&{&1.key == nil, -(&1.cost || 0), &1.key})
  end

  @doc """
  The issue keys of the agent pull requests of the sessions `ids`, as
  `{session_id, key}` pairs. A session without a pull request with an
  issue key has no pair. The cost lines read them
  (`Geared.Analytics.CostLines`).
  """
  def session_issue_pairs(ids) do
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

    for {session, url} <- links, key <- keys(prs[url]), key, uniq: true, do: {session, key}
  end

  defp keys(%PullRequest{issue_keys: [_ | _] = keys}), do: keys
  defp keys(_pr), do: [nil]

  # Every link, one for each session and pull request.
  defp links do
    from(e in Event,
      where: e.kind == "pull_request",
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

  @doc """
  Code survival by age after the merge: for each age that the sync
  measured, the share of added lines still in the default branch, for
  the pull requests merged in the window.
  """
  def survival_curve(filters) do
    urls =
      from(e in Event, where: e.kind == "pull_request", select: fragment("?->>'url'", e.data))
      |> access(filters)

    from(s in "pull_request_survival",
      join: p in PullRequest,
      on: p.id == s.pull_request_id,
      where: p.additions > 0 and p.url in subquery(urls),
      where: p.merged_at >= ^filters.since and p.merged_at < ^filters.until,
      group_by: s.age_days,
      order_by: s.age_days,
      select: {s.age_days, sum(s.surviving_lines), sum(p.additions), count(p.id)}
    )
    |> Repo.all()
    |> Enum.map(fn {age, lines, added, prs} -> %{age: age, survival: lines / added, prs: prs} end)
  end
end
