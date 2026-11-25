defmodule Geared.Analytics.Outcomes do
  @moduledoc """
  Pull request outcomes for the outcomes page.

  Rules:

  - A pull request counts in a window when its first link (the time that
    the agent created it, or the time of the pull request for a trailer
    link) is in the window. The agent and team filters apply to the links.
  - Merge rate is merged pull requests divided by pull requests that are
    merged or closed. Open pull requests are not in the rate.
  - The cost of a session is split evenly across the pull requests that it
    is linked to. The sum of the cost of all pull requests is then the sum
    of the cost of the linked sessions, and never more.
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
    cost = allocate(links, session_costs(links))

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

  @doc false
  # Splits the cost of each session evenly across its pull requests.
  def allocate(links, session_costs) do
    per_session =
      links |> Enum.group_by(& &1.session_id) |> Map.new(fn {s, l} -> {s, length(l)} end)

    links
    |> Enum.group_by(& &1.url)
    |> Map.new(fn {url, ls} ->
      shares = for l <- ls, c = session_costs[l.session_id], do: c / per_session[l.session_id]
      {url, if(shares == [], do: nil, else: Enum.sum(shares))}
    end)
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
      survival_median_age_days:
        checked
        |> Enum.map(&(DateTime.diff(&1.pr.survival_checked_at, &1.pr.merged_at) / 86_400))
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

  defp session_costs(links) do
    ids = links |> Enum.map(& &1.session_id) |> Enum.uniq()

    from(e in Event,
      where: e.kind == "request" and e.session_id in ^ids,
      group_by: e.session_id,
      select: {e.session_id, sum(cost_sql(e.data))}
    )
    |> Repo.all()
    |> Map.new()
  end
end
