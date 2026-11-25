defmodule Geared.DashboardTest do
  use Geared.DataCase, async: true

  import Geared.Fixtures
  alias Geared.{Dashboard, Telemetry}

  @all %{since: ~U[1970-01-01 00:00:00Z], team: nil}

  defp cumulative_cost(value) do
    %{
      "resourceMetrics" => [
        %{
          "resource" => %{
            "attributes" => [%{"key" => "team.name", "value" => %{"stringValue" => "probe"}}]
          },
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => "claude_code.cost.usage",
                  "sum" => %{
                    "aggregationTemporality" => 2,
                    "dataPoints" => [
                      %{"asDouble" => value, "timeUnixNano" => "1795611951666000000"}
                    ]
                  }
                }
              ]
            }
          ]
        }
      ]
    }
  end

  setup do
    Telemetry.ingest("metrics", otlp("claude_metrics"))
    Telemetry.ingest("logs", otlp("claude_logs"))
    :ok
  end

  test "sums only delta points" do
    Telemetry.ingest("metrics", cumulative_cost(100.0))
    s = Dashboard.summary(@all)

    assert_in_delta s.cost, 0.00697, 0.00001

    assert s.tokens == %{
             "input" => 2.0,
             "output" => 494.0,
             "cacheRead" => 12062.0,
             "cacheCreation" => 33003.0
           }

    assert s.decisions == %{"accept" => 1.0}
    assert s.sessions == 1

    assert [%{tool: "Bash", calls: 1, failures: 1}, %{tool: "Write", calls: 1, failures: 0}] =
             s.tool_results
  end

  test "filters by team and lists teams" do
    assert Dashboard.teams() == ["probe"]
    assert Dashboard.summary(%{@all | team: "probe"}).cost > 0
    assert Dashboard.summary(%{@all | team: "other"}).cost == 0.0
  end
end
