defmodule Geared.Analytics.Overview do
  @moduledoc """
  The numbers of the home page, for one window, in total and by team.

  - Leverage: deliveries per hour of human attention.
  - Cost: agent spend per delivery.
  - Rework: how many pull requests needed follow-up commits, and how many
    were closed without a merge.

  Definitions:

  - A delivery is an AI-assisted pull request that was merged in the
    window: the agent created it, or it contains an agent commit
    (`Geared.Outcomes`). An agent commit pushed to the default branch
    without a pull request is not a delivery, so a pull request with five
    commits and five direct commits do not count differently. The team of
    a delivery is the team of its first linked session.
  - Leverage counts only the deliveries of interactive sessions. A delivery
    from an autonomous session (`Geared.Analytics.Modes`) had no person in
    its session, so it is in `autonomous_deliveries` and not in the ratio.
  - The size of a delivery is the lines added plus the lines deleted of a
    merged pull request. `median_size` is the median over the deliveries
    of interactive sessions with line counts, the deliveries of Leverage,
    and `sized` is their count. A size does not change Leverage: it shows when
    Leverage rose only because the changes became smaller.
  - `lines` is the sum of the sizes of all deliveries with line counts,
    nil without one, and `sized_all` is their count. `median_size_all` is
    their median, the size behind the cost per change. Lockfiles and
    generated code count, because GitHub gives only the totals.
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
  alias Geared.Outcomes.PullRequest

  @doc """
  The numbers for one window: `total` and a list of `teams`. `human` is the
  result of `Geared.Analytics.Timing.human_seconds/1` for the window, when
  the caller has it already.

  When `human` also has `days`, a map from each UTC day of the window to
  its human seconds, `total.days` has one row for each of these days: the
  deliveries, the deliveries of interactive sessions, the spend and the
  human hours of the day. The rows add up to
  the total. `Geared.Analytics.period/1` resamples them for the interval
  of a change. Without `days`, `total.days` is nil.
  """
  def overview(filters, human \\ nil) do
    delivered = linked_prs(filters, :merged_at)
    resolved = linked_prs(filters, :resolved_at)
    teams = session_teams(Enum.map(delivered ++ resolved, & &1.session_id), filters)
    deliveries = delivered |> with_team(filters, teams) |> with_modes()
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
        numbers(
          team,
          Enum.filter(deliveries, &(&1.team == team)),
          Map.get(human.teams, team, 0.0),
          Map.get(spend, team, 0.0),
          Enum.filter(resolved, &(&1.team == team))
        )
      end)

    total =
      numbers(
        :total,
        deliveries,
        human.total,
        spend |> Map.values() |> Enum.sum(),
        resolved
      )

    days = human[:days] && days(human.days, deliveries, spend_rows)

    %{
      total: Map.put(total, :days, days),
      teams: team_rows,
      coverage: Delivery.hook_coverage(filters)
    }
  end

  defp days(human_days, deliveries, spend_rows) do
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
        spend: Map.get(spend, day, 0.0),
        hours: seconds / 3600
      }
    end
  end

  defp numbers(team, deliveries, human_seconds, spend, resolved) do
    count = length(deliveries)
    autonomous = Enum.count(deliveries, &(&1.mode == :autonomous))
    hours = human_seconds / 3600
    merged = Enum.filter(resolved, &(&1.state == "merged"))
    rework_known = Enum.filter(merged, &(&1.commits_after_open != nil))

    all_sizes =
      for %{additions: added, deletions: deleted} = d <- deliveries,
          is_integer(added) and is_integer(deleted),
          do: {d.mode, added + deleted}

    sizes = for {mode, size} <- all_sizes, mode != :autonomous, do: size
    all_sizes = Enum.map(all_sizes, &elem(&1, 1))

    %{
      team: team,
      deliveries: count,
      autonomous_deliveries: autonomous,
      interactive: count - autonomous,
      human_hours: hours,
      spend: spend,
      ratio: if(count > autonomous and hours > 0, do: (count - autonomous) / hours),
      spend_per_delivery: if(count > 0 and spend > 0, do: spend / count),
      median_size: Stats.quantile(sizes, 0.5),
      sized: length(sizes),
      lines: if(all_sizes != [], do: Enum.sum(all_sizes)),
      median_size_all: Stats.quantile(all_sizes, 0.5),
      sized_all: length(all_sizes),
      rework:
        if(rework_known != [],
          do: Enum.count(rework_known, &(&1.commits_after_open > 0)) / length(rework_known)
        ),
      rejected: if(resolved != [], do: (length(resolved) - length(merged)) / length(resolved))
    }
  end

  defp session_teams(ids, filters) do
    name = team_namer(filters)

    from(f in SessionFacts,
      where: f.session_id in ^Enum.uniq(ids),
      group_by: f.session_id,
      select:
        {f.session_id,
         %{
           team: coalesce(max(f.otel_team), max(f.team)),
           person: coalesce(max(f.otel_person), max(f.person))
         }}
    )
    |> Repo.all()
    |> Map.new(fn {id, owner} -> {id, %{owner | team: name.(owner.team)}} end)
  end

  # Merged pull requests with `merged_at` in the window, with the team and
  # the mode of their session.
  defp with_modes(deliveries) do
    modes = Geared.Analytics.Modes.of(Enum.map(deliveries, & &1.session_id))
    Enum.map(deliveries, &Map.put(&1, :mode, modes[&1.session_id]))
  end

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
        where: not is_nil(p.first_linked_at),
        select: %{
          url: p.url,
          repo: p.repo,
          number: p.number,
          title: p.title,
          at: p.merged_at,
          state: p.state,
          additions: p.additions,
          deletions: p.deletions,
          commits_after_open: p.commits_after_open,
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

  @doc """
  The URLs of the deliveries of `overview/1`: the pull requests that it
  counts as Delivered, with the same team and person rules. With
  `:interactive`, only the deliveries that it counts as interactive, the
  base of the leverage ratio.
  """
  def delivered_urls(filters, :all), do: filters |> delivery_rows() |> Enum.map(& &1.url)

  def delivered_urls(filters, :interactive) do
    for d <- with_modes(delivery_rows(filters)), d.mode != :autonomous, do: d.url
  end

  @doc """
  The deliveries of `overview/1`, one row for each pull request: `url`,
  `repo`, `number`, `title`, `at` (the merge time), `additions` and
  `deletions` (nil before the sync), `session_id` and `agent` of its first
  link, and the `team` and `person` of that session.
  """
  def delivery_rows(filters) do
    delivered = linked_prs(filters, :merged_at)
    with_team(delivered, filters, session_teams(Enum.map(delivered, & &1.session_id), filters))
  end

  @doc "The number of merged pull requests first linked by an autonomous session."
  def autonomous_deliveries(filters) do
    filters |> delivery_rows() |> with_modes() |> Enum.count(&(&1.mode == :autonomous))
  end

  @doc "The spend of all model requests in the window, in USD, as in `overview/1`."
  def total_spend(filters), do: filters |> spend() |> Map.values() |> Enum.sum()

  @doc """
  The spend of each person in the window, as `{person, spend}`, from the
  same rows as `total_spend/1`. The spend of sessions without a person has
  the person nil.
  """
  def spend_by_person(filters), do: Enum.to_list(spend(filters, "person"))

  defp spend(filters, group \\ "team"), do: filters |> spend_rows(group) |> sum_spend()

  # The spend of each team and UTC day. A row covers one hour or one UTC
  # day, so its first event gives its day.
  defp spend_rows(filters, group \\ "team") do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT #{group} AS key, first::date AS day, coalesce(sum(cost), 0) AS spend
      FROM rows WHERE requests > 0 GROUP BY 1, 2
      """
    )
  end

  defp sum_spend(rows) do
    rows
    |> Enum.group_by(& &1.key)
    |> Map.new(fn {key, rs} -> {key, Enum.sum_by(rs, & &1.spend)} end)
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
    delivered = linked_prs(filters, :merged_at)
    resolved = linked_prs(filters, :resolved_at)
    owners = session_teams(Enum.map(delivered ++ resolved, & &1.session_id), filters)

    deliveries =
      delivered |> with_team(filters, owners) |> with_modes() |> Enum.group_by(& &1.person)

    resolved = resolved |> with_team(filters, owners) |> Enum.group_by(& &1.person)
    human = (human || Timing.human_seconds(filters)).people
    spend = spend(filters, "person")

    [Map.keys(human), Map.keys(spend), Map.keys(deliveries), Map.keys(resolved)]
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.map(fn person ->
      person
      |> numbers(
        Map.get(deliveries, person, []),
        Map.get(human, person, 0.0),
        Map.get(spend, person, 0.0),
        Map.get(resolved, person, [])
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
    |> numbers([], 0.0, 0.0, [])
    |> Map.delete(:team)
    |> Map.put(:person, person)
  end

  def daily_spend(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT ((hour AT TIME ZONE 'UTC') AT TIME ZONE $9)::date AS day,
        CASE WHEN sum(requests) = 0 THEN 0 ELSE sum(cost) END AS spend,
        sum(priced) < sum(requests) AS incomplete
      FROM rows WHERE events > 0 GROUP BY 1
      """,
      [Geared.Analytics.timezone()],
      hours: true
    )
    |> Map.new(&{&1.day, &1})
  end
end
