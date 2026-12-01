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
  - The values, their samples and the change always show. A row is not a
    verdict: the page takes the verdict of Leverage, Cost and Slip from
    the weekly impact (`Geared.Annotations.Impact`), which has a band.
  - Total spend and spend per active person show for both windows.
  - The reach of the after window does not need the before data, because
    the reach gate of the weekly impact reads it too.
  - Code survival compares both windows at the oldest age that both
    have, because older merges had more time to lose lines. The escape
    rate has the same bias (later merges had less time for a revert), and
    the page says so.
  - Another annotation overlaps when it falls inside the windows and it
    touches the numbers: the teams meet (one of them is for all teams, or
    both are for the same team), and the other annotation is for all
    people or for the same person (without case). So a change for all
    people overlaps a change for one person, but a change for one person
    does not overlap a change for more people: one coaching session does
    not hide the result of an org change. The repository is a label, so it
    does not narrow the overlap.
  - A change for one person compares only the data of that person. The
    "Active people" row is then 1 or 0, and the spend per active person is
    the spend of the person.
  - Tooling rows, from the functions of the other pages:
    - Approvals by hand per session: `Geared.Analytics.Permissions.approvals_by_hand/1`
      divided by the main sessions of `Geared.Analytics.headline/1`.
    - Tool failure rate: the failures of all tools divided by their calls
      (`Geared.Analytics.tool_results/1`).
    - Skill runs per session: each main session counts once for each named
      skill that it ran (`Geared.Analytics.Skills.by_root/1`, the rule of
      the skills page), divided by the main sessions. A run without a skill
      name does not count.
    - Repeated context share: the cost of the cache read tokens divided by
      the cost of all token types (`Geared.Analytics.cost_by_type/1`), the
      share of the context page.
    - Model mix: the share of the spend of each of the #{3} models with the
      most spend in both windows together (`Geared.Analytics.models/1`), so
      both windows show the same models. A model without spend in a window
      with spend has 0%.

  The comparison says what changed in the same period. It cannot say
  that the annotation caused the change.
  """

  import Ecto.Query, except: [windows: 2, windows: 3]
  import Geared.Analytics.Query, only: [access: 2, person_sessions: 2]

  alias Geared.Activity.Event
  alias Geared.Analytics
  alias Geared.Analytics.{Outcomes, Permissions, Skills}
  alias Geared.Annotations.Reach
  alias Geared.Outcomes.PullRequest
  alias Geared.Repo

  @days [7, 14, 28]
  @min_prs 5
  @mix_models 3

  def days, do: @days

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

  @doc """
  Whether `other` touches the numbers of `annotation`: the teams meet (team
  nil is all teams), and `other` is for all people or for the person of
  `annotation`.
  """
  def touches?(other, annotation),
    do: meet?(other.team, annotation.team) and person(other) in [nil, person(annotation)]

  defp meet?(nil, _), do: true
  defp meet?(_, nil), do: true
  defp meet?(a, b), do: a == b

  defp person(%{person: p}) when is_binary(p), do: String.downcase(p)
  defp person(_annotation), do: nil

  @doc """
  The `others` that fall inside the windows of `annotation` and touch its
  numbers (`touches?/2`). Pass only the annotations that the viewer may see.
  """
  def overlaps(annotation, others, %{before: {since, _}, after: {_, until}}) do
    Enum.filter(others, fn other ->
      other.id != annotation.id and touches?(other, annotation) and
        DateTime.compare(other.at, since) != :lt and DateTime.compare(other.at, until) == :lt
    end)
  end

  @doc """
  One metric row. `values` and `sample` are `{before, later}`. The status
  is `:unknown` when a value is nil, else `:ok`. A known row has a change
  for any sample. A share changes in percentage points, the other units
  change in percent of the before value.
  """
  def row(spec, {before, later} = values, {_, _} = sample) do
    status = if is_nil(before) or is_nil(later), do: :unknown, else: :ok

    Map.merge(spec, %{
      before: before,
      after: later,
      sample: sample,
      status: status,
      change: if(status == :ok, do: change(spec.unit, values))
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
          # The period has the people and the baseline of the after
          # window already.
          known = %{active: active_after, baseline: period.context.baseline}

          got =
            for {side, f} <- [before: before_f, after: after_f],
                {key, fun} <- side_funs(f),
                not (side == :after and Map.has_key?(known, key)),
                into: %{},
                do: {{side, key}, fun}

          got =
            got
            |> Analytics.concurrently()
            |> Map.merge(Map.new(known, fn {key, v} -> {{:after, key}, v} end))

          sides =
            for(
              key <- Map.keys(side_funs(before_f)),
              into: %{},
              do: {key, {got[{:before, key}], got[{:after, key}]}}
            )
            |> Map.merge(%{total: {period.previous, period.overview.total}})

          {active_before, _} = sides.active
          sides = Map.put(sides, :people, pair(sides.active, &length/1))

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

  # The people with an active day in a window, the same rule as Adoption.
  defp active(filters), do: Geared.Analytics.People.active_people(filters)

  # The numbers of one window that the period does not have.
  defp side_funs(f) do
    %{
      active: fn -> active(f) end,
      headline: fn -> Analytics.headline(f) end,
      baseline: fn -> Analytics.baseline(f) end,
      survival: fn -> survival(f) end,
      approvals: fn -> Permissions.approvals_by_hand(f) end,
      tools: fn -> Analytics.tool_results(f) end,
      skills: fn -> f |> Skills.by_root() |> Enum.sum_by(fn {_, s} -> MapSet.size(s) end) end,
      types: fn -> Analytics.cost_by_type(f) end,
      models: fn -> model_spend(f) end
    }
  end

  # The spend of each model, over all agents. A model without a price
  # counts as 0.
  defp model_spend(f) do
    f
    |> Analytics.models()
    |> Enum.group_by(& &1.model, &(&1.cost || 0))
    |> Map.new(fn {model, costs} -> {model, Enum.sum(costs)} end)
  end

  # Spend calls the spend without a model name Unassigned.
  defp model_label(nil), do: "Unassigned"
  defp model_label(model), do: model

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
          unit: :ratio
        },
        pair(sides.total, & &1.ratio),
        deliveries
      ),
      row(
        %{
          key: :friction,
          per: "changes",
          label: label(:cost_per_change),
          unit: :usd
        },
        pair(sides.total, & &1.spend_per_delivery),
        deliveries
      ),
      row(
        %{key: :slip, per: "changes", label: label(:escape_rate), unit: :share},
        pair(sides.total, & &1.escape),
        deliveries
      ),
      row(
        %{
          key: :cost_per_session,
          per: "sessions",
          label: "Cost per session",
          unit: :usd
        },
        pair(sides.headline, &if(&1.sessions > 0, do: &1.cost / &1.sessions)),
        sessions
      ),
      row(
        %{key: :people, per: "sessions", label: "Active people", unit: :count},
        sides.people,
        sessions
      ),
      row(
        %{key: :spend, metric: :spend, per: "sessions", unit: :usd},
        spend,
        sessions
      ),
      row(
        %{
          key: :spend_per_person,
          metric: :spend_per_person,
          per: "sessions",
          unit: :usd
        },
        {per_person(spend, sides.people, 0), per_person(spend, sides.people, 1)},
        sessions
      ),
      row(
        %{
          key: :survival,
          per: "pull requests",
          label: if(age, do: "Code survival at day #{age}", else: "Code survival"),
          unit: :share
        },
        pair(sides.survival, &(age && &1[age][:share])),
        pair(sides.survival, &((age && &1[age][:prs]) || 0))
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
            unit: unit
          },
          pair(sides.baseline, &Map.fetch!(&1[side], key)),
          pair(sides.baseline, & &1[side].merged)
        )
      end ++ tooling_rows(sides, sessions)
  end

  defp tooling_rows(sides, sessions) do
    calls = pair(sides.tools, fn tools -> Enum.sum_by(tools, & &1.calls) end)
    failures = pair(sides.tools, fn tools -> Enum.sum_by(tools, & &1.failures) end)
    per_session = &divide(&1, sessions)

    [
      row(
        %{
          key: :approvals_per_session,
          per: "sessions",
          label: "#{GearedWeb.Metrics.name(:approvals_by_hand)} per session",
          unit: :decimal
        },
        per_session.(sides.approvals),
        sessions
      ),
      row(
        %{
          key: :tool_failures,
          per: "tool calls",
          label: "#{GearedWeb.Metrics.name(:tool_failure_rate)}: share of the calls",
          unit: :share
        },
        divide(failures, calls),
        calls
      ),
      row(
        %{key: :skill_runs, per: "sessions", label: "Skill runs per session", unit: :decimal},
        per_session.(sides.skills),
        sessions
      ),
      row(
        %{
          key: :context_share,
          per: "sessions",
          label: "#{GearedWeb.Metrics.name(:context_cost)}: share of the token cost",
          unit: :share
        },
        pair(sides.types, &context_share/1),
        sessions
      )
    ] ++ model_rows(sides.models, sessions)
  end

  # Each side divided by the same side of `by`, nil when that side is 0.
  defp divide({a, b}, {by_a, by_b}), do: {ratio(a, by_a), ratio(b, by_b)}

  defp ratio(_n, by) when by == 0, do: nil
  defp ratio(n, by), do: n / by

  defp context_share(types) do
    total = types |> Map.values() |> Enum.sum_by(&(&1 || 0))
    ratio(types["cache_read"] || 0, total)
  end

  # One row for each of the models with the most spend in both windows.
  defp model_rows({before, later}, sessions) do
    totals = {before |> Map.values() |> Enum.sum(), later |> Map.values() |> Enum.sum()}

    Map.merge(before, later, fn _model, a, b -> a + b end)
    |> Enum.filter(fn {_model, cost} -> cost > 0 end)
    |> Enum.sort_by(fn {model, cost} -> {-cost, model} end)
    |> Enum.take(@mix_models)
    |> Enum.with_index()
    |> Enum.map(fn {{model, _cost}, i} ->
      row(
        %{
          key: {:model, i},
          per: "sessions",
          label: "Model mix: #{model_label(model)}",
          unit: :share
        },
        divide({Map.get(before, model, 0), Map.get(later, model, 0)}, totals),
        sessions
      )
    end)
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
    # The links of each pull request, through the index on their URL. A
    # link is a hook row without a person, so the person filter reads the
    # sessions of the person.
    links =
      from(e in Event,
        where: e.kind == "pull_request" and fragment("?->>'url'", e.data) == parent_as(:pr).url,
        select: 1
      )
      |> access(Map.delete(filters, :person))
      |> person_sessions(filters)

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
