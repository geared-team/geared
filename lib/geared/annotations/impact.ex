defmodule Geared.Annotations.Impact do
  @moduledoc """
  The weekly Leverage, Cost and Slip of the teams that had a change,
  against the teams that did not have it in the same weeks: a difference
  in differences. Without enough comparison teams, against the weeks of
  the same teams before the change: own history.

  - Weeks: 7-day weeks from the time of the change
    (`Geared.Analytics.TeamWeeks`), at most #{6} before and #{6} after it.
    Only complete weeks count: a week after the change must end before
    now, and a week before it must start after the first data
    (`Geared.Analytics.first_time/0`).
  - Teams with the change: the team of the change. For a change for all
    teams, all team weeks that the viewer may see.
  - Comparison teams: the other teams that the viewer may see, without the
    teams that have their own change in these weeks. A change for all
    teams has none. A lead never gets numbers of a team outside their
    teams. A change for one person does not take a team out of the
    comparison.
  - Method, for each metric:
    - Comparison, when each of the four groups (with and without the
      change, before and after it) has #{3} team weeks with a value, and
      #{2} comparison teams have a value. Effect: (mean after - mean
      before) of the teams with the change, minus the same difference of
      the comparison teams.
    - Own history, else, when the teams with the change have values in
      #{3} calendar weeks before and #{3} after. Only the teams with values
      on both sides count. Effect: for each team, its mean after - its
      mean before, then the average over the teams, weighted by their
      team weeks with a value. So a team with a different level and other
      weeks with a value cannot move the effect. The effect also includes
      all else that changed in these weeks, so it is weaker evidence.
    - Else the metric shows "Not enough data".
  - The means are over the team weeks with a value.
  - Band: the 2.5% and 97.5% quantiles of the effect over 2,000 bootstrap
    samples. Each sample draws the team weeks of each group again, with
    replacement. With own history, a group is one team before or after
    the change. The seed is fixed. Weeks of one team are not
    independent, so the band is too narrow when a team has a trend of its
    own.

  The comparison assumes that both groups would have moved in parallel
  without the change. Neither method proves that the change caused the
  difference.

  A change for one person has no weekly impact: the team weeks hold whole
  teams, not one person, so the estimate has the status `:one_person`.
  """

  alias Geared.Analytics
  alias Geared.Analytics.{Stats, TeamWeeks}
  alias Geared.Annotations.Comparison

  @weeks 6
  @min_team_weeks 3
  @min_control_teams 2

  # {key, metric of `GearedWeb.Metrics`, unit}
  @metrics [
    leverage: {:leverage, :ratio},
    cost: {:cost_per_change, :usd},
    slip: {:escape_rate, :share}
  ]

  @doc "The metrics of the effect: `{key, name, base, unit}`, with the names of the registry."
  def metrics do
    for {key, {metric, unit}} <- @metrics,
        do: {key, GearedWeb.Metrics.name(metric), GearedWeb.Metrics.short(metric), unit}
  end

  def minimums, do: %{team_weeks: @min_team_weeks, control_teams: @min_control_teams}

  @doc """
  The weeks `first..last` around the change at `anchor`, or an error:
  `:not_started` without a complete week after the change, `:no_before`
  without a complete week of data before it.
  """
  def weeks(anchor, first_time, now) do
    week = TeamWeeks.week_seconds()
    last = min(Integer.floor_div(DateTime.diff(now, anchor), week) - 1, @weeks - 1)

    first =
      case first_time do
        nil -> 0
        t -> max(-Integer.floor_div(DateTime.diff(anchor, t), week), -@weeks)
      end

    cond do
      last < 0 -> {:error, :not_started}
      first > -1 -> {:error, :no_before}
      true -> {:ok, first, last}
    end
  end

  @doc """
  The comparison teams of a change: the `visible` teams without the teams
  that have the change and without the teams that have their own change
  between `since` and `until`. `annotations` are the changes that the
  viewer sees.
  """
  def comparison_teams(annotation, visible, annotations, {since, until}) do
    busy =
      for a <- annotations,
          a.id != annotation.id,
          a.team != nil,
          is_nil(a.person),
          DateTime.compare(a.at, since) != :lt and DateTime.compare(a.at, until) == :lt,
          do: a.team

    visible |> Enum.reject(&(changed?(annotation, &1) or &1 in busy)) |> Enum.sort()
  end

  # A change without a team applies to all teams.
  defp changed?(annotation, team), do: annotation.team in [nil, team]

  @doc """
  The estimate of a change. `filters` are the analytics filters of the
  viewer (`teams`). Returns a map with `status`:
  `:one_person`, `:not_started`, `:no_before` or `:ok`. With `:ok`, it has the team of
  the change (nil for all teams), the comparison teams, the weeks and one
  entry for each metric (see `metric/4`).
  """
  def estimate(annotation, filters, annotations, now \\ DateTime.utc_now())

  def estimate(%{person: person}, _filters, _annotations, _now) when is_binary(person),
    do: %{status: :one_person}

  def estimate(annotation, filters, annotations, now) do
    anchor = TeamWeeks.anchor(annotation.at)

    case weeks(anchor, Analytics.first_time(), now) do
      {:ok, first, last} ->
        span =
          {elem(TeamWeeks.window(anchor, first), 0), elem(TeamWeeks.window(anchor, last), 1)}

        control = comparison_teams(annotation, visible_teams(filters.teams), annotations, span)
        rows = TeamWeeks.rows(filters, anchor, first, last)
        {treated, rows} = Enum.split_with(rows, &changed?(annotation, &1.team))
        compared = Enum.filter(rows, &(&1.team in control))

        %{
          status: :ok,
          team: annotation.team,
          control: control,
          weeks: Enum.to_list(first..last),
          span: span,
          overlaps:
            Comparison.overlaps(annotation, annotations, %{
              before: {elem(span, 0), nil},
              after: {nil, elem(span, 1)}
            }),
          metrics:
            for {key, label, per, unit} <- metrics() do
              Map.merge(
                %{key: key, label: label, per: per, unit: unit},
                metric(treated, compared, key, first..last)
              )
            end
        }

      {:error, reason} ->
        %{status: reason}
    end
  end

  defp visible_teams(:all), do: Analytics.teams()
  defp visible_teams(teams), do: teams

  @doc """
  One metric, from the team week rows of the teams with the change
  (`treated`) and of the comparison teams: the method (`:comparison`,
  `:own_history`, or nil with too few team weeks), the status (`:ok` or
  `:small`), the effect with its band, the team weeks of each group
  (`counts`), the calendar weeks of own history (`own_weeks`), the means
  before and after of own history (`Stats.team_means/1`), and the weekly
  series. With own history, the series has no comparison values.
  """
  def metric(treated, control, key, weeks) do
    values = fn rows, pred ->
      for r <- rows, pred.(r.week), v = Map.get(r, key), v != nil, do: v
    end

    groups = %{
      treated_before: values.(treated, &(&1 < 0)),
      treated_after: values.(treated, &(&1 >= 0)),
      control_before: values.(control, &(&1 < 0)),
      control_after: values.(control, &(&1 >= 0))
    }

    control_teams = for(r <- control, Map.get(r, key) != nil, uniq: true, do: r.team)
    counts = Map.new(groups, fn {k, vs} -> {k, length(vs)} end)
    enough? = &(&1 >= @min_team_weeks)

    # Own history: the values of each team with the change that has values
    # before and after it, and the calendar weeks of these values.
    own =
      for {team, rows} <- Enum.group_by(treated, & &1.team),
          before = values.(rows, &(&1 < 0)),
          later = values.(rows, &(&1 >= 0)),
          before != [] and later != [],
          reduce: %{} do
        acc -> Map.merge(acc, %{{team, :before} => before, {team, :after} => later})
      end

    own_weeks =
      for r <- treated,
          Map.has_key?(own, {r.team, :before}),
          Map.get(r, key) != nil,
          uniq: true,
          do: r.week

    own_weeks = %{
      before: Enum.count(own_weeks, &(&1 < 0)),
      after: Enum.count(own_weeks, &(&1 >= 0))
    }

    {mean_before, mean_after} = Stats.team_means(own)

    method =
      cond do
        Enum.all?(Map.values(counts), enough?) and length(control_teams) >= @min_control_teams ->
          :comparison

        enough?.(own_weeks.before) and enough?.(own_weeks.after) ->
          :own_history

        true ->
          nil
      end

    level = level(groups)

    series =
      for k <- weeks do
        t = Stats.mean(values.(treated, &(&1 == k)))
        c = if method != :own_history, do: Stats.mean(values.(control, &(&1 == k)))
        %{week: k, treated: t, control: c, expected: c && level && c + level}
      end

    Map.merge(
      %{
        method: method,
        series: series,
        counts: counts,
        own_weeks: own_weeks,
        control_teams: length(control_teams),
        mean_before: mean_before,
        mean_after: mean_after
      },
      case method do
        :comparison -> groups |> Stats.bootstrap(&Stats.did/1) |> Map.put(:status, :ok)
        :own_history -> own |> Stats.bootstrap(&Stats.team_shift/1) |> Map.put(:status, :ok)
        nil -> %{status: :small, effect: nil, low: nil, high: nil}
      end
    )
  end

  # The gap between the two groups before the change. The comparison line
  # moves by it, so it shows where the teams with the change would be if
  # they had moved as the comparison teams did.
  defp level(%{treated_before: [_ | _] = tb, control_before: [_ | _] = cb}),
    do: Stats.mean(tb) - Stats.mean(cb)

  defp level(_groups), do: nil
end
