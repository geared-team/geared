defmodule Geared.Analytics.BurnTest do
  # The minimum group and the time zone are application config, so these
  # tests do not run at the same time as others.
  use Geared.DataCase, async: false

  alias Geared.{Ingest, Notify}
  alias Geared.Analytics.Burn

  test "the forecast adds the average trailing day, with a band from the lowest to the highest day" do
    trailing = [10.0, 20.0, 30.0, 0.0, 10.0, 20.0, 50.0]
    f = Burn.forecast(100.0, trailing, 3.5)

    assert_in_delta f.daily, 20.0, 1.0e-9
    assert_in_delta f.end, 100.0 + 20.0 * 3.5, 1.0e-9
    assert_in_delta f.low, 100.0, 1.0e-9
    assert_in_delta f.high, 100.0 + 50.0 * 3.5, 1.0e-9
  end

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

    # The 7 full days before today: Oct 27 to Nov 2, $100 in all.
    assert_in_delta burn.forecast.daily, 100.0 / 7, 1.0e-9
    assert_in_delta burn.forecast.end, 50.0 + 100.0 / 7 * 27.5, 1.0e-9
    assert_in_delta burn.elapsed, 2.5, 1.0e-9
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

    filters = %{teams: ["platform"], person: nil, agent: "codex", visible: []}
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

  test "the seat cost of the month is a fixed amount in the total, the forecast and the alerts" do
    now = DateTime.utc_now()
    request("a1", DateTime.add(now, -1), 4.0, "platform", "ana@acme.com")
    request("g1", DateTime.add(now, -1), 5.0, "growth", "cy@acme.com")
    {:ok, _} = Geared.Seats.save(%{"claude_code" => "4", "claude_code_price" => "30"})

    filters = %{teams: ["platform"], person: nil, agent: nil, visible: []}
    burn = Burn.burn(filters, now)

    # Platform has 1 of the 2 active people, so it gets half of the month.
    month = 4 * 30.0 * burn.last_day.day / (365.25 / 12) / 2
    assert_in_delta burn.seats, month, 1.0e-9
    assert_in_delta burn.spent, 4.0 + month, 1.0e-9
    assert burn.forecast.low >= burn.spent
    assert_in_delta burn.spent, Notify.month_spend("platform", now), 1.0e-9
  end

  test "the month follows the minimum group" do
    now = DateTime.utc_now()
    request("a1", DateTime.add(now, -1), 4.0, "platform", "ana@acme.com")
    min_group_size(2)

    assert Burn.burn(%{teams: ["platform"], person: nil, agent: nil, visible: []}, now) ==
             %{withheld: true}

    # The viewer sees the team when the viewer may see each person of it.
    assert %{withheld: false} =
             Burn.burn(
               %{teams: ["platform"], person: nil, agent: nil, visible: ["ana@acme.com"]},
               now
             )
  end
end
