defmodule Geared.Analytics.SeatCostTest do
  # One test sets the time zone, which is application config, so these
  # tests do not run at the same time as others.
  use Geared.DataCase, async: false

  alias Geared.Ingest
  alias Geared.Analytics.SeatCost

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp log(session, email, team, at, body, extra) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => body},
                  "attributes" =>
                    [attr("session.id", session), attr("user.email", email)] ++ extra
                }
              ]
            }
          ]
        }
      ]
    })
  end

  setup do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    at = DateTime.add(now, -86_400)

    log("a1", "ana@acme.com", "platform", at, "claude_code.user_prompt", [])
    log("b1", "bo@acme.com", "platform", at, "claude_code.user_prompt", [])
    log("c1", "cy@acme.com", "data", at, "claude_code.user_prompt", [])
    # A headless session (`claude -p`) is not interactive, so its person is
    # not active.
    log("d1", "bot@acme.com", "data", at, "claude_code.api_request", [
      attr("request_id", "r-d1"),
      attr("query_source", "sdk")
    ])

    week = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      person: nil,
      agent: nil
    }

    %{week: week, seats: [%{agent: "claude_code", count: 10, price: 100.0}]}
  end

  test "a whole calendar month costs exactly the price, and part of a month its part" do
    seats = [%{agent: "claude_code", count: 10, price: 100.0}]
    org = &%{since: &1, until: &2, teams: :all, person: nil, agent: nil}

    # Nobody used the agent in these months, but the organization pays its seats.
    assert SeatCost.cost(org.(~U[2025-11-01 00:00:00Z], ~U[2025-12-01 00:00:00Z]), seats) ==
             1000.0

    assert SeatCost.cost(org.(~U[2025-02-01 00:00:00Z], ~U[2025-03-01 00:00:00Z]), seats) ==
             1000.0

    half = SeatCost.cost(org.(~U[2025-11-01 00:00:00Z], ~U[2025-11-16 00:00:00Z]), seats)
    assert_in_delta half, 500.0, 1.0e-9

    # October 16 to November 16: 16 of 31 days, then 15 of 30 days.
    across = SeatCost.cost(org.(~U[2025-10-16 00:00:00Z], ~U[2025-11-16 00:00:00Z]), seats)
    assert_in_delta across, 1000.0 * (16 / 31 + 15 / 30), 1.0e-9
  end

  test "the months follow the local calendar of the dashboard time zone" do
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")
    on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)

    # November in Sao Paulo starts and ends at 03:00 UTC.
    assert SeatCost.months(~U[2025-11-01 03:00:00Z], ~U[2025-12-01 03:00:00Z]) == 1.0
  end

  test "a team and a person get the share of the active people", %{week: week, seats: seats} do
    all = SeatCost.cost(week, seats)
    assert all > 0

    # 3 active people: ana and bo in platform, cy in data. The headless bot does not count.
    assert_in_delta SeatCost.cost(%{week | teams: ["platform"]}, seats), all * 2 / 3, 1.0e-9
    assert_in_delta SeatCost.cost(%{week | teams: ["data"]}, seats), all / 3, 1.0e-9
    assert_in_delta SeatCost.cost(%{week | person: "ana@acme.com"}, seats), all / 3, 1.0e-9
    assert SeatCost.cost(%{week | person: "bot@acme.com"}, seats) == 0.0

    # Nobody used Codex: a team gets none of its seats.
    assert SeatCost.cost(%{week | teams: ["data"]}, [%{agent: "codex", count: 2, price: 50.0}]) ==
             0.0
  end

  test "no price gives no seat cost, also for an agent filter without a price", %{
    week: week,
    seats: seats
  } do
    assert SeatCost.cost(week, []) == nil
    assert SeatCost.cost(%{week | agent: "codex"}, seats) == nil
    assert SeatCost.cost(%{week | agent: "claude_code"}, seats) == SeatCost.cost(week, seats)
  end
end
