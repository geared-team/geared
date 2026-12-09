defmodule Geared.Analytics.BurnTest do
  # The time zone is application config, so these tests do not run at the
  # same time as others.
  use Geared.DataCase, async: false

  alias Geared.{Holidays, Ingest, Notify}
  alias Geared.Analytics.Burn

  test "a day is far above normal over twice the median and over the median plus 3 deviations" do
    steady = List.duplicate(10.0, 10) ++ [8.0, 12.0, 9.0, 11.0]

    assert Burn.spike(25.0, steady) == 10.0
    assert Burn.spike(19.0, steady) == nil

    # Noisy days: twice the median is not enough when the days spread wide.
    noisy = [2.0, 20.0, 4.0, 18.0, 6.0, 16.0, 8.0, 14.0, 10.0, 12.0, 1.0, 19.0, 3.0, 17.0]
    assert Burn.spike(25.0, noisy) == nil
    assert Burn.spike(40.0, noisy) == 11.0

    # A spike does not raise its own threshold: it is not in the days before.
    assert Burn.spike(1000.0, steady) == 10.0

    # No usual spend yet: nothing to compare with.
    assert Burn.spike(50.0, List.duplicate(0.0, 14)) == nil
  end

  test "build marks spikes against the 14 days before each day, also across the month start" do
    clock = %{
      today: ~D[2026-11-03],
      month_start_date: ~D[2026-11-01],
      last_day: ~D[2026-11-30],
      month_start: ~U[2026-11-01 00:00:00Z],
      month_end: ~U[2026-12-01 00:00:00Z]
    }

    october = for d <- 18..31, into: %{}, do: {Date.new!(2026, 10, d), 10.0}
    daily = Map.merge(october, %{~D[2026-11-01] => 10.0, ~D[2026-11-02] => 40.0})
    burn = Burn.build(daily, clock, ~U[2026-11-03 12:00:00Z])

    assert Enum.map(burn.days, &{&1.day, &1.total, &1.spike}) == [
             {~D[2026-11-01], 10.0, nil},
             {~D[2026-11-02], 50.0, 10.0},
             {~D[2026-11-03], 50.0, nil}
           ]

    # History from Oct 18: two full weeks from Tuesday, Oct 20 to 26 ($70)
    # and Oct 27 to Nov 2 ($100).
    assert burn.history_days == 16
    f = burn.forecast
    assert f.weeks == 2
    assert_in_delta f.week, 85.0, 1.0e-9
    assert_in_delta f.week_low, 73.0, 1.0e-9
    assert_in_delta f.week_high, 97.0, 1.0e-9

    # Half of today and 4 weeks more: each draw is between all quiet weeks
    # (65 + 3 * 70) and all busy weeks (95 + 3 * 100).
    assert 50.0 + 275.0 <= f.low and f.low < f.end and f.end < f.high
    assert f.high <= 50.0 + 395.0
    assert_in_delta burn.elapsed, 2.5, 1.0e-9
    assert burn.outlook == %{needs: 6}
  end

  # Four weeks from Monday, Sep 7, 2026: $100 on weekdays and $10 on
  # weekends. Sep 7 is a public holiday in Brazil, with no spend.
  defp pool(change \\ %{}) do
    for w <- 0..3 do
      for i <- 0..6 do
        d = Date.add(~D[2026-09-07], 7 * w + i)
        cost = if Date.day_of_week(d) <= 5, do: 100.0, else: 10.0
        cost = if d == ~D[2026-09-07], do: 0.0, else: cost
        {d, Map.get(change, d, cost)}
      end
    end
  end

  # Two full weeks from Monday, Oct 5, 2026.
  defp two_weeks, do: for(k <- 0..13, do: {Date.add(~D[2026-10-05], k), 1.0})

  test "a day without spend does not collapse the band" do
    f = Burn.forecast(500.0, pool(), two_weeks())

    # The old forecast took the lowest day for each day left: $0.
    assert f.low > 500.0
    assert f.low < f.end and f.end <= f.high
    # A draw of the week with the $0 Monday costs $100 less.
    assert_in_delta f.end, 500.0 + 1040.0, 1.0e-9
    assert_in_delta f.low, 500.0 + 940.0, 1.0e-9
  end

  test "the band widens when the past weeks vary more" do
    steady = Burn.forecast(0.0, pool(%{~D[2026-09-07] => 100.0}), two_weeks())
    assert steady.low == steady.high

    # The same mean, but two quiet weeks and two busy weeks.
    varied =
      pool(%{~D[2026-09-07] => 100.0})
      |> Enum.with_index()
      |> Enum.map(fn {week, w} ->
        Enum.map(week, fn {d, c} -> {d, if(rem(w, 2) == 0, do: c * 0.5, else: c * 1.5)} end)
      end)
      |> then(&Burn.forecast(0.0, &1, two_weeks()))

    assert varied.high - varied.low > 0
    assert varied.week_high - varied.week_low > steady.week_high - steady.week_low
  end

  test "a holiday swaps with a normal day of the same weekday only when a region is set" do
    brazil = Holidays.dates(%Holidays.Setting{country: "BR"}, ~D[2026-09-01], ~D[2026-10-31])
    assert MapSet.subset?(MapSet.new([~D[2026-09-07], ~D[2026-10-04], ~D[2026-10-12]]), brazil)
    none = Holidays.dates(%Holidays.Setting{}, ~D[2026-09-01], ~D[2026-10-31])
    assert none == MapSet.new()

    # No region: the $0 holiday is a normal Monday, so some weeks are lower,
    # and Monday, Oct 12 costs as much as other Mondays.
    plain = Burn.forecast(0.0, pool(), two_weeks(), none)
    assert plain.week_low < 520.0
    assert_in_delta plain.end, 1040.0, 1.0e-9

    # Brazil: Sep 7 on a normal Monday costs $100, so each past week is a
    # typical week. Monday, Oct 12 is a holiday, so it takes the median of
    # the past holidays: Sep 7 ($0) and Sunday, Oct 4 ($10).
    region = Burn.forecast(0.0, pool(), two_weeks(), brazil)
    assert region.week_low == 520.0 and region.week_high == 520.0
    assert_in_delta region.end, 1040.0 - 100.0 + 5.0, 1.0e-9
  end

  test "the seeded forecast is the same for the same data" do
    varied = pool(%{~D[2026-09-15] => 300.0, ~D[2026-09-24] => 0.0})
    assert Burn.forecast(10.0, varied, two_weeks()) == Burn.forecast(10.0, varied, two_weeks())
  end

  test "with fewer than 2 full weeks of history there is no forecast" do
    clock = %{
      today: ~D[2026-11-20],
      month_start_date: ~D[2026-11-01],
      last_day: ~D[2026-11-30],
      month_start: ~U[2026-11-01 00:00:00Z],
      month_end: ~U[2026-12-01 00:00:00Z]
    }

    daily = for k <- 1..13, into: %{}, do: {Date.add(~D[2026-11-20], -k), 5.0}
    burn = Burn.build(daily, clock, ~U[2026-11-20 12:00:00Z])

    assert burn.history_days == 13
    assert burn.forecast == nil
    assert burn.outlook == %{needs: 7}

    # One more day of spend before makes 2 full weeks.
    burn = Burn.build(Map.put(daily, ~D[2026-11-06], 5.0), clock, ~U[2026-11-20 12:00:00Z])
    assert burn.history_days == 14
    assert burn.forecast.weeks == 2

    # The rest of today counts from the start of the hour, so a reload in
    # the same hour gives the same forecast, and the next hour less.
    later = Burn.build(Map.put(daily, ~D[2026-11-06], 5.0), clock, ~U[2026-11-20 12:59:59Z])
    assert later.forecast.end == burn.forecast.end
    next = Burn.build(Map.put(daily, ~D[2026-11-06], 5.0), clock, ~U[2026-11-20 13:00:00Z])
    assert next.forecast.end < burn.forecast.end
  end

  test "the line through the weekly totals gives the next periods" do
    # $10 more each week. The newest week starts on Nov 20 and has $170.
    rising = Enum.map(0..7, &(100.0 + 10 * &1))
    next_week = Burn.trend(rising, ~D[2026-11-20], Date.range(~D[2026-11-27], ~D[2026-12-03]))
    assert_in_delta next_week.total, 180.0, 1.0e-9
    assert_in_delta next_week.low, 180.0, 1.0e-9
    assert_in_delta next_week.high, 180.0, 1.0e-9

    four = Burn.trend(rising, ~D[2026-11-20], Date.range(~D[2026-11-27], ~D[2026-12-24]))
    assert_in_delta four.total, 180.0 + 190.0 + 200.0 + 210.0, 1.0e-9

    # Weeks around the line give a band, wider for a longer period.
    noisy = Enum.zip_with(rising, [20, -20, 10, -10, 20, -20, 10, -10], &(&1 + &2))
    week = Burn.trend(noisy, ~D[2026-11-20], Date.range(~D[2026-11-27], ~D[2026-12-03]))
    month = Burn.trend(noisy, ~D[2026-11-20], Date.range(~D[2026-11-27], ~D[2026-12-24]))
    assert week.low < week.total and week.total < week.high
    assert month.high - month.low > week.high - week.low

    # A falling line stops at zero.
    falling = Enum.map(0..7, &(70.0 - 10 * &1))
    gone = Burn.trend(falling, ~D[2026-11-20], Date.range(~D[2027-01-01], ~D[2027-03-31]))
    assert gone.total == 0.0 and gone.low == 0.0
  end

  test "the outlook covers the next month and the next calendar quarter" do
    weeks =
      for k <- 8..1//-1 do
        for i <- 0..6, do: {Date.add(~D[2026-11-27], -7 * k + i), 10.0}
      end

    outlook = Burn.outlook(weeks, ~D[2026-11-27])
    assert outlook.weeks == 8
    assert {outlook.month.first, outlook.month.last} == {~D[2026-12-01], ~D[2026-12-31]}
    assert_in_delta outlook.month.total, 310.0, 1.0e-9
    assert {outlook.quarter.first, outlook.quarter.last} == {~D[2027-01-01], ~D[2027-03-31]}
    assert_in_delta outlook.quarter.total, 900.0, 1.0e-9
    assert Burn.outlook(Enum.drop(weeks, 3), ~D[2026-11-27]) == %{needs: 3}
  end

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}

  defp request(session, at, cost, team, person) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("user.email", person),
                    attr("request_id", "r-#{session}"),
                    attr("cost_usd", cost)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  setup do
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")
    on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)
  end

  test "the month total is the spend of the budget alerts, and the budget is the team setting" do
    now = DateTime.utc_now()
    at = DateTime.add(now, -1)
    request("a1", at, 4.0, "platform", "ana@acme.com")
    request("b1", at, 6.0, "platform", "bo@acme.com")
    request("g1", at, 5.0, "growth", "cy@acme.com")
    {:ok, _} = Notify.save_setting(%{"team" => "platform", "budget_usd" => "50"})

    filters = %{teams: ["platform"], person: nil, agent: "codex"}
    burn = Burn.burn(filters, now)

    assert List.last(burn.days).total == burn.spent
    assert_in_delta burn.spent, Notify.month_spend("platform", now), 1.0e-9
    assert_in_delta burn.spent, 10.0, 1.0e-9
    assert burn.budget == 50.0

    # All teams have no budget yet, and more than one team is no budget.
    all = Burn.burn(%{filters | teams: :all}, now)
    assert_in_delta all.spent, 15.0, 1.0e-9
    assert all.budget == nil
    assert Burn.burn(%{filters | teams: ["platform", "growth"]}, now).budget == nil
  end
end
