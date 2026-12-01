defmodule Geared.Annotations.Comparison do
  @moduledoc """
  Compares the numbers before and after an annotation. The numbers come
  from the same functions as the other pages, so they match them.

  Window rules (pure functions, see the tests):

  - Both windows have the same length: the chosen days (7, 14 or 28), cut
    at `now`. The page passes the data end as `now`
    (`GearedWeb.DateRange.data_end/2`), so the days after the newest
    event do not count as zero. When the after window is not complete,
    the before window is cut to the same length, so the two windows stay
    equal.
  - The before window needs data for all of its time, as for the change
    on the home page (`Geared.Analytics.period/1`). Without it, Geared
    shows no comparison.
  - The values, their samples and the change always show. A change is a
    verdict only when both windows have the minimum sample: 10 sessions
    for the session numbers, 5 deliveries for Leverage, Cost and Slip,
    and 5 pull requests for survival and for each side of the agent and
    human numbers. Below these sizes, one session or pull request can
    move a number by 10% or more, so the page shows the change as within
    noise.
  - Total spend and spend per active person show for both windows. They
    are neutral: a change of spend is not good or bad.
  - The reach of the after window does not need the before data, because
    the reach gate of the weekly impact reads it too.
  - Code survival compares both windows at the oldest age that both
    have, because older merges had more time to lose lines. The escape
    rate has the same bias (later merges had less time for a revert), and
    the page says so.
  - Two annotations overlap when one of them falls inside the windows of
    the other and their scopes meet: one of them is for all teams, or both
    are for the same team. The repository is a label, so it does not
    narrow the overlap.

  The comparison says what changed in the same period. It cannot say
  that the annotation caused the change.
  """

  import Ecto.Query, except: [windows: 2, windows: 3]
  import Geared.Analytics.Query, only: [access: 2]

  alias Geared.Activity.Event
  alias Geared.Analytics
  alias Geared.Analytics.Outcomes
  alias Geared.Annotations.Reach
  alias Geared.Outcomes.PullRequest
  alias Geared.Repo

  @days [7, 14, 28]
  @min_sessions 10
  @min_deliveries 5
  @min_prs 5

  def days, do: @days
  def minimums, do: %{sessions: @min_sessions, deliveries: @min_deliveries, prs: @min_prs}

  @doc """
  The before and after windows of an annotation at `at`, for `days` days,
  cut at `now`. `length` is in seconds and is 0 when `at` is after `now`.
  """
  def windows(at, days, now) when days in @days do
    full = days * 86_400
    length = full |> min(DateTime.diff(now, at)) |> max(0)

    %{
      full: full,
      length: length,
      before: {DateTime.add(at, -length), at},
      after: {at, DateTime.add(at, length)}
    }
  end

  @doc "Whether the scopes of two annotations meet. Team nil is all teams."
  def same_scope?(a, b), do: is_nil(a.team) or is_nil(b.team) or a.team == b.team

  @doc """
  The `others` that fall inside the windows of `annotation` and share its
  scope. Pass only the annotations that the viewer may see.
  """
  def overlaps(annotation, others, %{before: {since, _}, after: {_, until}}) do
    Enum.filter(others, fn other ->
      other.id != annotation.id and same_scope?(annotation, other) and
        DateTime.compare(other.at, since) != :lt and DateTime.compare(other.at, until) == :lt
    end)
  end

  @doc """
  One metric row. `values` and `sample` are `{before, later}`. The status
  is `:unknown` when a value is nil, `:small` when the smaller sample is
  below `min`, else `:ok`. A known row has a change for any sample. A share
  changes in percentage points, the other units change in percent of the
  before value.
  """
  def row(spec, {before, later} = values, {_, _} = sample, min) do
    status =
      cond do
        is_nil(before) or is_nil(later) -> :unknown
        Kernel.min(elem(sample, 0), elem(sample, 1)) < min -> :small
        true -> :ok
      end

    Map.merge(spec, %{
      before: before,
      after: later,
      sample: sample,
      min: min,
      status: status,
      change: if(status != :unknown, do: change(spec.unit, values))
    })
  end

  defp change(:share, {before, later}), do: {:points, (later - before) * 100}
  defp change(_unit, {before, _later}) when before == 0, do: nil
  defp change(_unit, {before, later}), do: {:percent, (later - before) / before * 100}

  @doc """
  The comparison of an annotation. `filters` are the analytics filters for
  the scope of the annotation (`teams`, `person`, `agent`).

  `status` is `:not_started` when the after window has no time yet,
  `:no_before` when the data does not cover the before window, else `:ok`
  with the metric rows and the reach of each window
  (`Geared.Annotations.Reach.window/3`, nil when the annotation rolls out
  nothing that Geared can see).
  """
  def compare(annotation, filters, days, now \\ DateTime.utc_now()) do
    w = windows(annotation.at, days, now)
    result = %{windows: w, rows: [], survival_age: nil, reach: nil}

    if w.length == 0 do
      Map.put(result, :status, :not_started)
    else
      window = fn {since, until} -> Map.merge(filters, %{since: since, until: until}) end
      after_f = window.(w.after)
      before_f = window.(w.before)
      period = Analytics.period(after_f)

      # The gate reads the after window, so its reach does not need the
      # before data.
      active_after = active(after_f)
      reach_after = Reach.window(annotation, after_f, active_after)
      result = %{result | reach: reach_after && %{before: nil, after: reach_after}}

      cond do
        is_nil(period.previous) ->
          Map.put(result, :status, :no_before)

        true ->
          active_before = active(before_f)

          sides = %{
            total: {period.previous, period.overview.total},
            headline: {Analytics.headline(before_f), Analytics.headline(after_f)},
            people: {length(active_before), length(active_after)},
            baseline: {Analytics.baseline(before_f), period.context.baseline},
            survival: {survival(before_f), survival(after_f)}
          }

          {before_survival, after_survival} = sides.survival
          age = survival_age(counts(before_survival), counts(after_survival))

          reach =
            reach_after &&
              %{before: Reach.window(annotation, before_f, active_before), after: reach_after}

          Map.merge(result, %{
            status: :ok,
            rows: rows(sides, age),
            survival_age: age,
            reach: reach
          })
      end
    end
  end

  # The known active people of a window, as the "Active people" row counts
  # them.
  defp active(filters), do: for(p <- Analytics.people(filters).people, p.person, do: p.person)

  defp rows(sides, age) do
    deliveries = pair(sides.total, & &1.deliveries)
    sessions = pair(sides.headline, & &1.sessions)
    spend = pair(sides.total, & &1.spend)

    [
      row(
        %{
          key: :ratio,
          per: "changes",
          label: label(:leverage),
          unit: :ratio,
          better: :up
        },
        pair(sides.total, & &1.ratio),
        deliveries,
        @min_deliveries
      ),
      row(
        %{
          key: :friction,
          per: "changes",
          label: label(:cost_per_change),
          unit: :usd,
          better: :down
        },
        pair(sides.total, & &1.spend_per_delivery),
        deliveries,
        @min_deliveries
      ),
      row(
        %{key: :slip, per: "changes", label: label(:escape_rate), unit: :share, better: :down},
        pair(sides.total, & &1.escape),
        deliveries,
        @min_deliveries
      ),
      row(
        %{
          key: :cost_per_session,
          per: "sessions",
          label: "Cost per session",
          unit: :usd,
          better: :down
        },
        pair(sides.headline, &if(&1.sessions > 0, do: &1.cost / &1.sessions)),
        sessions,
        @min_sessions
      ),
      row(
        %{key: :people, per: "sessions", label: "Active people", unit: :count, better: nil},
        sides.people,
        sessions,
        @min_sessions
      ),
      row(
        %{key: :spend, metric: :spend, per: "sessions", unit: :usd, better: nil},
        spend,
        sessions,
        @min_sessions
      ),
      row(
        %{
          key: :spend_per_person,
          metric: :spend_per_person,
          per: "sessions",
          unit: :usd,
          better: nil
        },
        {per_person(spend, sides.people, 0), per_person(spend, sides.people, 1)},
        sessions,
        @min_sessions
      ),
      row(
        %{
          key: :survival,
          per: "pull requests",
          label: if(age, do: "Code survival at day #{age}", else: "Code survival"),
          unit: :share,
          better: :up
        },
        pair(sides.survival, &(age && &1[age][:share])),
        pair(sides.survival, &((age && &1[age][:prs]) || 0)),
        @min_prs
      )
    ] ++
      for {side, name} <- [agent: "agent", human: "human"],
          {key, label, unit} <- [
            {:median_hours_to_merge, "Time to merge", :hours},
            {:commits_after_open, "Commits after open", :count}
          ] do
        row(
          %{
            key: {side, key},
            per: "pull requests",
            label: "#{label}, #{name}",
            unit: unit,
            better: :down
          },
          pair(sides.baseline, &Map.fetch!(&1[side], key)),
          pair(sides.baseline, & &1[side].merged),
          @min_prs
        )
      end
  end

  defp pair({before, later}, fun), do: {fun.(before), fun.(later)}

  # A spend per person needs at least one person: with none, it is unknown.
  defp per_person(spend, people, side) do
    case {elem(spend, side), elem(people, side)} do
      {_, 0} -> nil
      {s, n} -> s / n
    end
  end

  defp counts(survival), do: Map.new(survival, fn {age, m} -> {age, m.prs} end)

  @doc """
  The survival age to compare, from the pull requests measured at each age
  in the two windows (`%{age => count}`). Older merges had more time to
  lose lines, so both windows use one age. The age is the oldest one where
  both windows reach the minimum sample. When no age reaches it, the age
  with the most pull requests in the smaller window. Nil when the windows
  share no age.
  """
  def survival_age(before, later) do
    before
    |> Map.keys()
    |> Enum.filter(&Map.has_key?(later, &1))
    |> Enum.max_by(
      fn age ->
        smaller = min(before[age], later[age])
        {smaller >= @min_prs, if(smaller >= @min_prs, do: age, else: smaller), age}
      end,
      fn -> nil end
    )
  end

  # Code survival at each measured age, for the agent pull requests merged
  # in the window. The pull requests are the agent side of
  # `Geared.Analytics.baseline/1`.
  defp survival(filters) do
    # The links of each pull request, through the index on their URL.
    links =
      from(e in Event,
        where: e.kind == "pull_request" and fragment("?->>'url'", e.data) == parent_as(:pr).url,
        select: 1
      )
      |> access(filters)

    prs =
      from(p in PullRequest,
        as: :pr,
        where: exists(subquery(links)) and p.additions > 0,
        where: p.merged_at >= ^filters.since and p.merged_at < ^filters.until
      )
      |> Repo.all()

    measures =
      from(s in "pull_request_survival",
        where: s.pull_request_id in ^Enum.map(prs, & &1.id),
        select: {s.pull_request_id, {s.age_days, s.surviving_lines}}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    counts =
      measures |> Map.values() |> List.flatten() |> Enum.frequencies_by(&elem(&1, 0))

    prs
    |> Outcomes.metrics(measures)
    |> Map.fetch!(:survival_by_age)
    |> Map.new(fn {age, share} -> {age, %{share: share, prs: counts[age]}} end)
  end

  defp label(metric), do: "#{GearedWeb.Metrics.name(metric)}: #{GearedWeb.Metrics.short(metric)}"
end
