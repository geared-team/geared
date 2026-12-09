defmodule Geared.Analytics.Burn do
  @moduledoc """
  The spend of the current calendar month against the budget, for the
  burn-up chart of the usage page, with a forecast for the end of the
  month, the next month and the next quarter. Days and the month are in
  the dashboard time zone, as for the budget alerts (`Geared.Notify`).

  Rules:

  - Spend is the cost of all model requests, as in `Geared.Notify.month_spend/2`.
    The budget covers all agents, so the agent filter does not apply.
  - The budget is the setting of the one team of the view, or the setting
    for all teams when the view has all teams. A view of more than one
    team, but not all, has no budget.
  - A week is 7 full days that end before today, so each week starts on
    the weekday of today. The history starts on the first day with spend.
    With fewer than 2 full weeks of history, there is no forecast.
  - End of the month: a block bootstrap. Geared builds the rest of the
    month, from today, 1,000 times from whole weeks, drawn at random from
    the last 8 full weeks (all full weeks when there are fewer). The
    last part of the month that is shorter than a week takes the matching
    days of one more drawn week. Today counts with the share of the day
    that is left from the start of the current hour, as the spend comes
    in hours (`Geared.Rollups`), so the forecast changes once an hour and
    not on each load. The median is the forecast, and the 10th to the 90th
    percentile is the band. The seed is fixed, so the same data gives the
    same forecast.
  - Public holidays (`Geared.Holidays`): a drawn day goes to a day of the
    same kind. A drawn holiday that lands on a normal day takes the median
    of the normal days of its weekday in the drawn weeks. A drawn normal
    day that lands on a holiday takes the median of the holidays in the
    drawn weeks. Without a value of the needed kind, the day keeps its
    spend. Without a holiday region, all days are normal.
  - The typical week is the median of the totals of the drawn weeks, with
    each holiday as a normal day, and its range is the 10th to the 90th
    percentile of these totals.
  - Next month and next quarter: a least squares line through the totals
    of the last 12 full weeks, summed over the days of the period. It
    needs 8 full weeks. The band adds the 10th and the 90th percentile
    of the distances of the weeks from the line, once for each week of the
    period. No value goes below zero. The next quarter is the calendar
    quarter after the current one.
  - A day is far above normal when its spend is more than twice the median
    of the 14 days before it, and more than that median plus 3 times
    their median absolute deviation. A day after 14 days with a median of
    zero is not marked.
  """

  alias Geared.{Analytics, Holidays, Notify, Repo, Rollups}
  alias Geared.Analytics.Stats

  @baseline 14
  @min_weeks 2
  @pool 8
  @runs 1000
  @line_min 8
  @line_max 12

  def min_weeks, do: @min_weeks
  def line_min, do: @line_min

  @doc """
  The burn-up of the view of `filters` (the teams) at `now`, with the
  budget and the name of the holiday `region` (nil without a region).
  """
  def burn(filters, now) do
    clock = clock(now)
    daily = daily(Map.merge(filters, %{since: clock.history_start, until: now, agent: nil}))
    region = Holidays.setting()
    holidays = Holidays.dates(region, Date.add(clock.today, -@line_max * 7), clock.last_day)

    clock
    |> Map.merge(build(daily, clock, now, holidays))
    |> Map.merge(%{budget: budget(filters.teams), region: Holidays.label(region)})
  end

  # Several teams have the sum of their budgets, when each team has one.
  defp budget(:all), do: budget_of(nil)

  defp budget(teams) do
    budgets = Enum.map(teams, &budget_of/1)
    if teams != [] and nil not in budgets, do: Enum.sum(budgets)
  end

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
  to USD), the `clock` of the month (`today`, `month_start_date`,
  `last_day`, `month_start` and `month_end`) and the public `holidays` (a
  set of dates). Returns the days of the month up to today with their
  spend, the total and a mark for each day far above normal, the days of
  history, the forecast for the end of the month (nil with too little
  history) and the `outlook` for the next month and quarter.
  """
  def build(daily, clock, now, holidays \\ MapSet.new()) do
    spend = fn d -> Map.get(daily, d, 0.0) end

    {days, total} =
      Date.range(clock.month_start_date, clock.today)
      |> Enum.map_reduce(0.0, fn d, sum ->
        cost = spend.(d)
        {%{day: d, cost: cost, total: sum + cost, spike: day_spike(spend, d)}, sum + cost}
      end)

    history = history_days(daily, clock.today)
    weeks = weeks(spend, clock.today, min(div(history, 7), @line_max))
    hour = %{DateTime.truncate(now, :second) | minute: 0, second: 0}
    left = max(DateTime.diff(clock.month_end, hour), 0) / 86_400

    %{
      days: days,
      elapsed: DateTime.diff(now, clock.month_start) / 86_400,
      spent: total,
      history_days: history,
      forecast:
        if(length(weeks) >= @min_weeks,
          do: forecast(total, Enum.take(weeks, -@pool), rest(clock, left), holidays)
        ),
      outlook: outlook(weeks, clock.today)
    }
  end

  # The full days from the first day with spend to yesterday.
  defp history_days(daily, today) do
    case for({d, cost} <- daily, cost > 0, Date.before?(d, today), do: d) do
      [] -> 0
      dates -> Date.diff(today, Enum.min(dates, Date))
    end
  end

  # The last `n` full weeks before today, the oldest first. Each week is a
  # list of 7 `{date, cost}`, from the weekday of today.
  defp weeks(spend, today, n) do
    for k <- n..1//-1 do
      for i <- 0..6, d = Date.add(today, -7 * k + i), do: {d, spend.(d)}
    end
  end

  # The days from today to the end of the month, each with the share of the
  # day that is left.
  defp rest(clock, left) do
    after_today = Date.diff(clock.last_day, clock.today)
    share = (left - after_today) |> max(0.0) |> min(1.0)
    [{clock.today, share} | for(k <- 1..after_today//1, do: {Date.add(clock.today, k), 1.0})]
  end

  @doc """
  The forecast for the end of the month (see the module doc): the `spent`
  total plus the block bootstrap of the `rest` of the month (a list of
  `{date, share of the day}`) from the `pool` of full weeks (lists of 7
  `{date, cost}`, from the weekday of the first day of `rest`). Returns
  the median `end`, the band from `low` to `high`, the number of `weeks`
  in the pool and the typical `week` from `week_low` to `week_high`.
  """
  def forecast(spent, pool, rest, holidays \\ MapSet.new()) do
    value = swap(pool, holidays)

    chunks =
      for chunk <- Enum.chunk_every(rest, 7) do
        pool
        |> Enum.map(fn week ->
          Enum.zip_reduce(chunk, week, 0.0, fn {d, share}, day, sum ->
            sum + share * value.(day, MapSet.member?(holidays, d))
          end)
        end)
        |> List.to_tuple()
      end

    sums = draws(chunks, length(pool))
    typical = Enum.map(pool, fn week -> Enum.sum_by(week, &value.(&1, false)) end)

    %{
      end: spent + Stats.quantile(sums, 0.5),
      low: spent + Stats.quantile(sums, 0.1),
      high: spent + Stats.quantile(sums, 0.9),
      weeks: length(pool),
      week: Stats.quantile(typical, 0.5),
      week_low: Stats.quantile(typical, 0.1),
      week_high: Stats.quantile(typical, 0.9)
    }
  end

  # The value of a drawn day on a target day that is a holiday or not (see
  # the module doc). The medians come from the pool once, so the swap uses
  # no random numbers.
  defp swap(pool, holidays) do
    {off, normal} =
      pool |> List.flatten() |> Enum.split_with(&MapSet.member?(holidays, elem(&1, 0)))

    by_weekday =
      normal
      |> Enum.group_by(&Date.day_of_week(elem(&1, 0)), &elem(&1, 1))
      |> Map.new(fn {weekday, costs} -> {weekday, Stats.quantile(costs, 0.5)} end)

    holiday = off |> Enum.map(&elem(&1, 1)) |> Stats.quantile(0.5)

    fn {date, cost}, to_holiday? ->
      case {MapSet.member?(holidays, date), to_holiday?} do
        {true, false} -> Map.get(by_weekday, Date.day_of_week(date), cost)
        {false, true} -> holiday || cost
        _same -> cost
      end
    end
  end

  # The sums of the draws: one week of the pool for each chunk.
  defp draws(chunks, size) do
    {sums, _state} =
      Enum.map_reduce(1..@runs, :rand.seed_s(:exsss, {1, 2, 3}), fn _, state ->
        Enum.reduce(chunks, {0.0, state}, fn totals, {sum, state} ->
          {i, state} = :rand.uniform_s(size, state)
          {sum + elem(totals, i - 1), state}
        end)
      end)

    sums
  end

  @doc """
  The forecast for the next month and the next calendar quarter after
  `today` from the full `weeks`, or `%{needs: n}` with the number of
  weeks that it still needs.
  """
  def outlook(weeks, _today) when length(weeks) < @line_min,
    do: %{needs: @line_min - length(weeks)}

  def outlook(weeks, today) do
    totals = Enum.map(weeks, fn week -> Enum.sum_by(week, &elem(&1, 1)) end)
    newest = weeks |> List.last() |> hd() |> elem(0)
    month = Date.add(Date.end_of_month(today), 1)
    quarter = Date.shift(Date.new!(today.year, div(today.month - 1, 3) * 3 + 1, 1), month: 3)

    %{
      weeks: length(totals),
      month: trend(totals, newest, Date.range(month, Date.end_of_month(month))),
      quarter:
        trend(
          totals,
          newest,
          Date.range(quarter, Date.end_of_month(Date.shift(quarter, month: 2)))
        )
    }
  end

  @doc """
  The spend of the days of `period` on the least squares line through the
  weekly `totals` (the oldest first, the newest week starts on `newest`),
  with the band from the distances of the weeks from the line. Returns
  `%{first, last, total, low, high}`.
  """
  def trend(totals, newest, period) do
    n = length(totals)
    xs = Enum.map(0..(n - 1)//1, &(&1 - n + 1))
    mx = Stats.mean(xs)
    my = Stats.mean(totals)
    sxx = Enum.sum_by(xs, &((&1 - mx) ** 2))
    slope = Enum.zip_reduce(xs, totals, 0.0, fn x, y, sum -> sum + (x - mx) * (y - my) end) / sxx
    at = fn x -> my + slope * (x - mx) end
    distances = Enum.zip_with(xs, totals, fn x, y -> y - at.(x) end)

    # A week of the line is centered on its 4th day.
    total = Enum.sum_by(period, &(at.((Date.diff(&1, newest) - 3) / 7) / 7))
    weeks = Enum.count(period) / 7

    %{
      first: period.first,
      last: period.last,
      total: max(total, 0.0),
      low: max(total + weeks * Stats.quantile(distances, 0.1), 0.0),
      high: max(total + weeks * Stats.quantile(distances, 0.9), 0.0)
    }
  end

  @doc """
  Today in the dashboard time zone, when its spend so far is far above
  normal by the rule of the chart: `%{day, cost, median}`, else nil. The
  spend covers the teams of `filters` and all agents, as the budget does.
  Today can only grow, so a spike stays a spike for the rest of the day.
  """
  def spike_today(filters, now) do
    today = clock(now).today
    since = DateTime.add(now, -(@baseline + 1) * 86_400)
    daily = daily(Map.merge(filters, %{since: since, until: now, agent: nil}))
    spend = fn d -> Map.get(daily, d, 0.0) end

    if median = day_spike(spend, today),
      do: %{day: today, cost: spend.(today), median: median}
  end

  @doc """
  The local days of the window of `filters` whose spend is far above
  normal by the rule of the chart: `%{day, cost, median}`, the oldest
  first. The spend covers the teams of `filters` and all agents, as the
  spike alert does. With `agent: :keep`, it covers the agent of `filters`,
  as the spend columns of the spend page do. The first day is the first
  whole local day of the window, because the spend of a day counts the
  whole day.
  """
  def spike_days(filters, opts \\ []) do
    since = DateTime.add(filters.since, -(@baseline + 1) * 86_400)
    agent = if opts[:agent] == :keep, do: filters[:agent]
    daily = daily(Map.merge(filters, %{since: since, agent: agent}))
    spend = fn d -> Map.get(daily, d, 0.0) end

    %{rows: [[first, last]]} =
      Repo.query!(
        """
        SELECT (($1::timestamptz AT TIME ZONE $3) - interval '1 microsecond' + interval '1 day')::date,
          (($2::timestamptz - interval '1 microsecond') AT TIME ZONE $3)::date
        """,
        [filters.since, filters.until, Analytics.timezone()]
      )

    for d <- Date.range(first, last, 1),
        median = day_spike(spend, d),
        do: %{day: d, cost: spend.(d), median: median}
  end

  # The mark of day `d` from the spend of each day (`spend`, a function).
  defp day_spike(spend, d),
    do: spike(spend.(d), for(k <- @baseline..1//-1, do: spend.(Date.add(d, -k))))

  @doc """
  Whether a day with `cost` is far above normal against the spend of the
  days `before` it (see the module doc). Returns nil, or the median.
  """
  def spike(cost, before) do
    median = Stats.quantile(before, 0.5)
    mad = before |> Enum.map(&abs(&1 - median)) |> Stats.quantile(0.5)
    if median > 0 and cost > 2 * median and cost > median + 3 * mad, do: median
  end

  # The local dates of the month of `now`, its start and its end, and the
  # start of the history: 13 weeks before today, one week more than the
  # line needs, so a first day without spend does not drop a week. Postgres
  # converts the times, so Geared needs no time zone database.
  defp clock(now) do
    %{rows: [[today, start_date, last_day, month_start, month_end, history_start]]} =
      Repo.query!(
        """
        SELECT l::date, date_trunc('month', l)::date,
          (date_trunc('month', l) + interval '1 month' - interval '1 day')::date,
          date_trunc('month', l) AT TIME ZONE $2,
          (date_trunc('month', l) + interval '1 month') AT TIME ZONE $2,
          (date_trunc('day', l) - $3::int * interval '1 day') AT TIME ZONE $2
        FROM (SELECT $1::timestamptz AT TIME ZONE $2 AS l) t
        """,
        [now, Analytics.timezone(), (@line_max + 1) * 7]
      )

    %{
      today: today,
      month_start_date: start_date,
      last_day: last_day,
      month_start: month_start,
      month_end: month_end,
      history_start: history_start
    }
  end
end
