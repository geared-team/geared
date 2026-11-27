defmodule Geared.Annotations.Impact do
  @moduledoc """
  The weekly Leverage, Cost and Slip of the teams that had a change,
  against the teams that did not have it in the same weeks: a difference
  in differences.

  - Weeks: 7-day weeks from the time of the change
    (`Geared.Analytics.TeamWeeks`), at most #{6} before and #{6} after it.
    Only complete weeks count: a week after the change must end before
    now, and a week before it must start after the first data
    (`Geared.Analytics.first_time/0`).
  - Teams with the change: the team of the change. A change for all teams
    has no comparison group, so it has no estimate.
  - Comparison teams: the other teams that the viewer may see, without the
    teams that have their own change in these weeks. A lead never gets
    numbers of a team outside their teams.
  - Each team and week follows the minimum group
    (`Geared.Analytics.Privacy`). A small team week is not in the means.
  - Effect: (mean after - mean before) of the teams with the change, minus
    the same difference of the comparison teams. The means are over the
    team weeks with a value.
  - Band: the 2.5% and 97.5% quantiles of the effect over 2,000 bootstrap
    samples. Each sample draws the team weeks of each of the four groups
    again, with replacement. The seed is fixed. Weeks of one team are not
    independent, so the band is too narrow when a team has a trend of its
    own.
  - Minimum: each of the four groups needs #{3} team weeks with a value,
    and the comparison group needs #{2} teams. Else the metric shows "Not
    enough data".

  The estimate assumes that both groups would have moved in parallel
  without the change. It does not prove that the change caused the
  difference.
  """

  alias Geared.Analytics
  alias Geared.Analytics.{Stats, TeamWeeks}
  alias Geared.Annotations.Comparison

  @weeks 6
  @min_team_weeks 3
  @min_control_teams 2

  @metrics [
    {:leverage, "Leverage", "deliveries per human hour", :ratio},
    {:cost, "Cost", "spend per delivery", :usd},
    {:slip, "Slip", "escape rate", :share}
  ]

  def metrics, do: @metrics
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
  The comparison teams of a change: the `visible` teams without the team of
  the change and without the teams that have their own change between
  `since` and `until`. `annotations` are the changes that the viewer sees.
  """
  def comparison_teams(annotation, visible, annotations, {since, until}) do
    busy =
      for a <- annotations,
          a.id != annotation.id,
          a.team != nil,
          DateTime.compare(a.at, since) != :lt and DateTime.compare(a.at, until) == :lt,
          do: a.team

    visible |> Enum.reject(&(&1 == annotation.team or &1 in busy)) |> Enum.sort()
  end

  @doc """
  The estimate of a change. `filters` are the analytics filters of the
  viewer (`teams` and `visible`). Returns a map with `status`:
  `:all_teams`, `:not_started`, `:no_before`, `:no_comparison` or `:ok`.
  With `:ok`, it has the comparison teams, the weeks and one entry for
  each metric with its weekly series, its effect and its status (`:ok` or
  `:small`).
  """
  def estimate(annotation, filters, annotations, now \\ DateTime.utc_now()) do
    anchor = TeamWeeks.anchor(annotation.at)

    with {:team, team} when is_binary(team) <- {:team, annotation.team},
         {:ok, first, last} <- weeks(anchor, Analytics.first_time(), now),
         span =
           {elem(TeamWeeks.window(anchor, first), 0), elem(TeamWeeks.window(anchor, last), 1)},
         visible = visible_teams(filters.teams),
         control when control != [] <- comparison_teams(annotation, visible, annotations, span) do
      rows = TeamWeeks.rows(%{filters | teams: [team | control]}, anchor, first, last)
      {treated, compared} = Enum.split_with(rows, &(&1.team == team))
      shown = &Enum.reject(&1, fn r -> r.withheld end)

      %{
        status: :ok,
        team: team,
        control: control,
        weeks: Enum.to_list(first..last),
        span: span,
        withheld: Enum.count(rows, & &1.withheld),
        overlaps:
          Comparison.overlaps(annotation, annotations, %{
            before: {elem(span, 0), nil},
            after: {nil, elem(span, 1)}
          }),
        metrics:
          for {key, label, per, unit} <- @metrics do
            Map.merge(
              %{key: key, label: label, per: per, unit: unit},
              metric(shown.(treated), shown.(compared), key, first..last)
            )
          end
      }
    else
      {:team, nil} -> %{status: :all_teams}
      {:error, reason} -> %{status: reason}
      [] -> %{status: :no_comparison}
    end
  end

  defp visible_teams(:all), do: Analytics.teams()
  defp visible_teams(teams), do: teams

  @doc """
  The weekly series, the effect and the status of one metric, from the
  team week rows of the teams with the change (`treated`) and of the
  comparison teams.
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

    enough? =
      Enum.all?(Map.values(counts), &(&1 >= @min_team_weeks)) and
        length(control_teams) >= @min_control_teams

    level = level(groups)

    series =
      for k <- weeks do
        t = Stats.mean(values.(treated, &(&1 == k)))
        c = Stats.mean(values.(control, &(&1 == k)))
        %{week: k, treated: t, control: c, expected: c && level && c + level}
      end

    Map.merge(
      %{series: series, counts: counts, control_teams: length(control_teams)},
      if(enough?,
        do: Map.put(Stats.did_interval(groups), :status, :ok),
        else: %{status: :small, effect: nil, low: nil, high: nil}
      )
    )
  end

  # The gap between the two groups before the change. The comparison line
  # moves by it, so it shows where the teams with the change would be if
  # they had moved as the comparison teams did.
  defp level(%{treated_before: [_ | _] = tb, control_before: [_ | _] = cb}),
    do: Stats.mean(tb) - Stats.mean(cb)

  defp level(_groups), do: nil
end
