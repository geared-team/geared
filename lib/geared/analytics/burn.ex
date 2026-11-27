defmodule Geared.Analytics.Burn do
  @moduledoc """
  The spend of the current calendar month against the budget, for the
  burn-up chart of the usage page. Days and the month are in the dashboard
  time zone, as for the budget alerts (`Geared.Notify`).

  Rules:

  - Spend is the cost of all model requests, as in `Geared.Notify.month_spend/2`.
    The budget covers all agents, so the agent filter does not apply.
  - Seats: the seat cost of the whole calendar month
    (`Geared.Analytics.SeatCost`, `month_seat_cost/2`) is a fixed amount
    from the first day. A whole month costs exactly the seat prices. It is
    in the month total, the forecast and the budget share. It is nil when
    no agent has a seat price.
  - The budget is the setting of the one team of the view, or the setting
    for all teams when the view has all teams. A view of more than one
    team, but not all, has no budget.
  - Forecast: the average daily spend of the last #{7} full days before
    today, for the rest of the month. The band uses the lowest and the
    highest of these days.
  - A day is far above normal when its spend is more than twice the median
    of the 14 days before it, and more than that median plus 3 times
    their median absolute deviation. A day after 14 days with a median of
    zero is not marked.
  - The month is a total over the teams of the view, so it follows the
    minimum group of the month (`Geared.Analytics.Privacy.withheld?/1`).
  """

  alias Geared.{Analytics, Notify, Repo, Rollups}
  alias Geared.Analytics.{Privacy, SeatCost}

  @trailing 7
  @baseline 14

  def trailing_days, do: @trailing
  def baseline_days, do: @baseline

  @doc """
  The burn-up of the view of `filters` (teams and viewer) at `now`, or
  `%{withheld: true}`.
  """
  def burn(filters, now) do
    clock = clock(now)
    month = Map.merge(filters, %{since: clock.month_start, until: now, agent: nil})

    if Privacy.withheld?(month) do
      %{withheld: true}
    else
      daily = daily(%{month | since: DateTime.add(clock.month_start, -@baseline * 86_400)})
      seats = month_seat_cost(filters, now)

      clock
      |> Map.merge(build(daily, clock, now, seats || 0.0))
      |> Map.merge(%{withheld: false, budget: budget(filters.teams), seats: seats})
    end
  end

  @doc """
  The seat cost of the whole calendar month of `now` for the view of
  `filters`, for all agents. Nil when no agent has a seat price. The burn-up
  and the budget alerts (`Geared.Notify.month_spend/2`) use it.
  """
  def month_seat_cost(filters, now) do
    clock = clock(now)

    filters
    |> Map.merge(%{since: clock.month_start, until: clock.month_end, agent: nil})
    |> SeatCost.cost()
  end

  defp budget(:all), do: budget_of(nil)
  defp budget([team]), do: budget_of(team)
  defp budget(_teams), do: nil

  defp budget_of(team) do
    case Notify.get_setting(team) do
      %{budget_usd: budget} -> budget
      nil -> nil
    end
  end

  # The spend of each local day of the filters.
  defp daily(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT date_trunc('day', (hour AT TIME ZONE 'UTC') AT TIME ZONE $9)::date AS day,
        coalesce(sum(cost), 0) AS cost
      FROM rows WHERE requests > 0 GROUP BY 1
      """,
      [Analytics.timezone()],
      hours: true
    )
    |> Map.new(&{&1.day, &1.cost * 1.0})
  end

  @doc """
  The burn-up from the spend of each local day (`daily`, a map from a date
  to USD) and the `clock` of the month: `today`, `month_start_date`,
  `last_day` and `month_end`. Returns the days of the month up to today
  with their spend, the total and a mark for each day far above normal,
  and the forecast to the end of the month. The totals start at `fixed`,
  the seat cost of the month.
  """
  def build(daily, clock, now, fixed \\ 0.0) do
    spend = fn d -> Map.get(daily, d, 0.0) end

    {days, total} =
      Date.range(clock.month_start_date, clock.today)
      |> Enum.map_reduce(fixed, fn d, sum ->
        cost = spend.(d)
        before = for k <- @baseline..1//-1, do: spend.(Date.add(d, -k))
        {%{day: d, cost: cost, total: sum + cost, spike: spike(cost, before)}, sum + cost}
      end)

    trailing = for k <- @trailing..1//-1, do: spend.(Date.add(clock.today, -k))
    left = max(DateTime.diff(clock.month_end, now), 0) / 86_400

    %{
      days: days,
      elapsed: DateTime.diff(now, clock.month_start) / 86_400,
      spent: total,
      forecast: forecast(total, trailing, left),
      trailing: trailing
    }
  end

  @doc """
  The forecast for the end of the month from the `spent` total, the spend
  of the trailing full days and the days `left` (a float): the average
  day for each day left, and a band from the lowest and the highest day.
  """
  def forecast(spent, trailing, left) do
    %{
      daily: Enum.sum(trailing) / length(trailing),
      end: spent + Enum.sum(trailing) / length(trailing) * left,
      low: spent + Enum.min(trailing) * left,
      high: spent + Enum.max(trailing) * left
    }
  end

  @doc """
  Whether a day with `cost` is far above normal against the spend of the
  days `before` it (see the module doc). Returns nil, or the median.
  """
  def spike(cost, before) do
    median = median(before)
    mad = before |> Enum.map(&abs(&1 - median)) |> median()
    if median > 0 and cost > 2 * median and cost > median + 3 * mad, do: median
  end

  defp median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1,
      do: Enum.at(sorted, mid),
      else: (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
  end

  # The local dates of the month of `now`, its start and its end. Postgres
  # converts the times, so Geared needs no time zone database.
  defp clock(now) do
    %{rows: [[today, start_date, last_day, month_start, month_end]]} =
      Repo.query!(
        """
        SELECT l::date, date_trunc('month', l)::date,
          (date_trunc('month', l) + interval '1 month' - interval '1 day')::date,
          date_trunc('month', l) AT TIME ZONE $2,
          (date_trunc('month', l) + interval '1 month') AT TIME ZONE $2
        FROM (SELECT $1::timestamptz AT TIME ZONE $2 AS l) t
        """,
        [now, Analytics.timezone()]
      )

    %{
      today: today,
      month_start_date: start_date,
      last_day: last_day,
      month_start: month_start,
      month_end: month_end
    }
  end
end
