defmodule Geared.Analytics.Outcomes do
  @moduledoc """
  Pull request outcomes for the outcomes page.

  Rules:

  - A pull request counts in a window when its first link (the time that
    the agent created it, or the time of the agent commit) is in the
    window. The agent and team filters apply to the links.
  - Merge rate is merged pull requests divided by pull requests that are
    merged or closed. Open pull requests are not in the rate.
  - The cost of a session is split evenly across the pull requests that it
    is linked to (`Geared.Analytics.Query.split_cost/2`).
  - Code survival is the share of added lines that are still in the
    default branch, for merged pull requests that Geared checked.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event
  alias Geared.Outcomes.PullRequest

  def outcomes(filters) do
    in_window =
      from(e in Event, where: e.kind == "pull_request", select: fragment("?->>'url'", e.data))
      |> scope(filters)
      |> Repo.all()
      |> MapSet.new()

    links = links()

    cost =
      split_cost(
        Enum.map(links, &{&1.session_id, &1.url}),
        session_costs(Enum.map(links, & &1.session_id))
      )

    prs =
      from(p in PullRequest, where: p.url in ^MapSet.to_list(in_window))
      |> Repo.all()
      |> Map.new(&{&1.url, &1})

    rows =
      links
      |> Enum.filter(&MapSet.member?(in_window, &1.url))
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

    summary(rows)
  end

  defp summary(rows) do
    synced = Enum.filter(rows, & &1.pr)
    merged = Enum.filter(synced, &(&1.pr.state == "merged"))
    closed = Enum.filter(synced, &(&1.pr.state == "closed"))
    open = Enum.filter(synced, &(&1.pr.state == "open"))
    resolved = length(merged) + length(closed)
    merged_cost = merged |> Enum.map(& &1.cost) |> Enum.reject(&is_nil/1)
    checked = Enum.filter(merged, &(&1.pr.surviving_lines && &1.pr.additions > 0))

    %{
      rows: rows,
      opened: length(rows),
      not_synced: length(rows) - length(synced),
      merged: length(merged),
      closed: length(closed),
      open: length(open),
      merge_rate: if(resolved > 0, do: length(merged) / resolved),
      median_hours_to_merge:
        merged |> Enum.map(&(DateTime.diff(&1.pr.merged_at, &1.pr.opened_at) / 3600)) |> median(),
      cost_per_merged: if(merged_cost != [], do: Enum.sum(merged_cost) / length(merged_cost)),
      survival:
        if(checked != [],
          do:
            Enum.sum_by(checked, & &1.pr.surviving_lines) /
              Enum.sum_by(checked, & &1.pr.additions)
        ),
      survival_checked: length(checked),
      reviews: review_load(synced),
      survival_median_age_days:
        for(
          r <- checked,
          r.pr.survival_checked_at && r.pr.merged_at,
          do: DateTime.diff(r.pr.survival_checked_at, r.pr.merged_at) / 86_400
        )
        |> median()
    }
  end

  defp median([]), do: nil

  defp median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1,
      do: Enum.at(sorted, mid),
      else: (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
  end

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

  # Review load on agent pull requests: reviews per pull request, the time to
  # the first review, and how much of it falls on one reviewer.
  defp review_load(rows) do
    reviewed = rows |> Enum.map(& &1.pr) |> Enum.filter(&(&1.reviews != nil))
    counts = reviewed |> Enum.flat_map(& &1.reviewers) |> Enum.frequencies()
    {top, top_count} = Enum.max_by(counts, &elem(&1, 1), fn -> {nil, 0} end)

    waits =
      for pr <- reviewed,
          pr.first_review_at && pr.opened_at,
          do: DateTime.diff(pr.first_review_at, pr.opened_at) / 3600

    %{
      prs: length(reviewed),
      per_pr: if(reviewed != [], do: Enum.sum_by(reviewed, & &1.reviews) / length(reviewed)),
      median_hours_to_first: median(waits),
      top_reviewer: top,
      top_share: if(reviewed != [], do: top_count / length(reviewed)),
      changes_requested:
        if(reviewed != [],
          do: Enum.count(reviewed, &(&1.changes_requested > 0)) / length(reviewed)
        )
    }
  end

  @doc """
  Code survival by age after the merge: for each age that the sync
  measured, the share of added lines still in the default branch.
  """
  def survival_curve(filters) do
    urls =
      from(e in Event, where: e.kind == "pull_request", select: fragment("?->>'url'", e.data))
      |> access(filters)

    from(s in "pull_request_survival",
      join: p in PullRequest,
      on: p.id == s.pull_request_id,
      where: p.additions > 0 and p.url in subquery(urls),
      group_by: s.age_days,
      order_by: s.age_days,
      select: {s.age_days, sum(s.surviving_lines), sum(p.additions), count(p.id)}
    )
    |> Repo.all()
    |> Enum.map(fn {age, lines, added, prs} -> %{age: age, survival: lines / added, prs: prs} end)
  end
end
