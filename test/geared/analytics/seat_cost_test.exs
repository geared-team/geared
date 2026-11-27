defmodule Geared.Analytics.SeatCostTest do
  use Geared.DataCase, async: true

  alias Geared.Ingest
  alias Geared.Analytics.SeatCost

  # One seat a day costs $1, so the expected values are easy to read.
  @month 365.25 / 12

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

    %{week: week, seats: [%{agent: "claude_code", count: 10, price: @month}]}
  end

  test "the organization pays every seat for the days of the window", %{week: week, seats: seats} do
    assert_in_delta SeatCost.cost(week, seats), 70.0, 1.0e-9

    fortnight = %{week | since: DateTime.add(week.until, -14 * 86_400)}
    assert_in_delta SeatCost.cost(fortnight, seats), 140.0, 1.0e-9

    # Nobody used Codex, but the organization still pays its seats.
    codex = [%{agent: "codex", count: 2, price: @month}]
    assert_in_delta SeatCost.cost(week, codex), 14.0, 1.0e-9
    assert SeatCost.cost(%{week | teams: ["data"]}, codex) == 0.0
  end

  test "a team and a person get the share of the active people", %{week: week, seats: seats} do
    # 3 active people: ana and bo in platform, cy in data. The headless bot does not count.
    assert_in_delta SeatCost.cost(%{week | teams: ["platform"]}, seats), 70.0 * 2 / 3, 1.0e-9
    assert_in_delta SeatCost.cost(%{week | teams: ["data"]}, seats), 70.0 / 3, 1.0e-9
    assert_in_delta SeatCost.cost(%{week | person: "ana@acme.com"}, seats), 70.0 / 3, 1.0e-9
    assert SeatCost.cost(%{week | person: "bot@acme.com"}, seats) == 0.0
  end

  test "no price gives no seat cost, also for an agent filter without a price", %{
    week: week,
    seats: seats
  } do
    assert SeatCost.cost(week, []) == nil
    assert SeatCost.cost(%{week | agent: "codex"}, seats) == nil
    assert_in_delta SeatCost.cost(%{week | agent: "claude_code"}, seats), 70.0, 1.0e-9
  end
end
