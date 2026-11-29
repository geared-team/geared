defmodule GearedWeb.ReviewTest do
  use Geared.DataCase, async: true

  alias Geared.Ingest
  alias GearedWeb.Review

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # A priced request and `calls` tool calls of team platform at `at`, the
  # first `failures` of them failed.
  defp work(id, at, cost, calls, failures) do
    records =
      [
        %{
          "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr("session.id", id),
            attr("request_id", "r-#{id}"),
            attr("cost_usd", "#{cost}")
          ]
        }
      ] ++
        for i <- 1..calls do
          %{
            "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, i), :nanosecond)}",
            "body" => %{"stringValue" => "claude_code.tool_result"},
            "attributes" => [
              attr("session.id", id),
              attr("tool_name", "Bash"),
              attr("tool_use_id", "#{id}-#{i}"),
              attr("success", "#{i > failures}")
            ]
          }
        end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  test "the month view compares each month with the one before, and a month to date has no change of its totals" do
    work("aug", ~U[2026-08-10 10:00:00Z], 5.0, 20, 2)
    work("sep", ~U[2026-09-10 10:00:00Z], 10.0, 20, 2)
    work("oct", ~U[2026-10-10 10:00:00Z], 20.0, 20, 4)
    work("nov", ~U[2026-11-10 10:00:00Z], 40.0, 20, 10)
    now = ~U[2026-11-20 12:00:00Z]

    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      chosen_teams: nil,
      person: nil,
      agent: nil,
      visible: :all
    }

    review = Review.months(filters, ~D[2026-11-20], now)

    assert [sep, oct, nov] = review.columns

    assert {sep.label, oct.label, nov.label} ==
             {"September 2026", "October 2026", "November 2026 (to date)"}

    # A whole month: the spend doubled from the month before.
    assert oct.cells.spend.value == "$20.00"
    assert oct.cells.spend.change.text == "↑ 100%"
    assert oct.cells.spend.href =~ "from=2026-10-01"
    assert oct.cells.spend.href =~ "to=2026-10-31"

    # The month to date shows its spend, without a change. Its tool failure
    # rate is a rate, so it has a change: 50% against 20%.
    assert nov.cells.spend.value == "$40.00"
    assert nov.cells.spend.change == nil
    assert nov.cells.tool_failure_rate.value == "50.0%"
    assert nov.cells.tool_failure_rate.change.text == "↑ 30.0 pts"
    assert nov.cells.spend.href =~ "to=2026-11-20"
  end
end
