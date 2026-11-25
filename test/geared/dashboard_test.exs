defmodule Geared.DashboardTest do
  use Geared.DataCase, async: true

  import Geared.Fixtures
  alias Geared.{Dashboard, Telemetry}

  @all %{since: ~U[1970-01-01 00:00:00Z], until: ~U[2100-01-01 00:00:00Z], team: nil, agent: nil}

  defp cumulative_lines(value) do
    point = %{
      "asInt" => value,
      "timeUnixNano" => "1795611951666000000",
      "attributes" => [%{"key" => "type", "value" => %{"stringValue" => "added"}}]
    }

    %{
      "resourceMetrics" => [
        %{
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => "claude_code.lines_of_code.count",
                  "sum" => %{"aggregationTemporality" => 2, "dataPoints" => [point]}
                }
              ]
            }
          ]
        }
      ]
    }
  end

  setup do
    for name <- ~w(claude_metrics codex_metrics), do: Telemetry.ingest("metrics", otlp(name))
    for name <- ~w(claude_logs codex_logs), do: Telemetry.ingest("logs", otlp(name))
    :ok
  end

  test "shows Claude Code and Codex in one summary" do
    s = Dashboard.summary(@all)

    assert s.headline.sessions == 2
    assert_in_delta s.headline.cost, 0.00697, 0.00001
    assert s.tokens["cache_read_tokens"] == 12_062 + 20_224
    assert s.tokens["output_tokens"] == 494 + 216

    assert [
             %{model: "claude-haiku-5-5", agent: "claude_code"},
             %{agent: "codex", cost: nil, tokens: codex_tokens}
           ] = s.models

    assert codex_tokens == 21_725 + 216 + 20_224
    assert_in_delta s.headline.agent_seconds, 9.275, 0.001

    assert [%{tool: "Bash", calls: 1, failures: 1} | rest] = s.tool_results
    assert Enum.find(rest, &(&1.tool == "exec_command")).failures == 0
  end

  test "sums only delta points" do
    Telemetry.ingest("metrics", cumulative_lines(100))

    assert Dashboard.summary(@all).measures["lines_added"] == 2.0
  end

  test "filters by team and by agent" do
    assert Dashboard.teams() == ["probe"]
    assert Dashboard.agents() == ["claude_code", "codex"]
    assert Dashboard.summary(%{@all | team: "probe"}).headline.cost > 0
    assert Dashboard.summary(%{@all | team: "other"}).headline.sessions == 0

    codex = Dashboard.summary(%{@all | agent: "codex"})
    assert codex.headline.sessions == 1
    assert codex.headline.cost == 0.0
  end

  test "gives every series one value for each bucket, with empty buckets included" do
    filters = %{@all | since: ~U[2026-11-22 12:00:00Z], until: ~U[2026-11-25 23:00:00Z]}
    %{buckets: buckets, rows: rows} = Dashboard.series(filters, "day")

    assert Enum.map(buckets, &NaiveDateTime.truncate(&1, :second)) ==
             [
               ~N[2026-11-22 00:00:00],
               ~N[2026-11-23 00:00:00],
               ~N[2026-11-24 00:00:00],
               ~N[2026-11-25 00:00:00]
             ]

    # The chart looks up each row by its bucket, so the values must be equal terms.
    assert Enum.all?(rows, &(&1.bucket in buckets))

    assert [%{agent: "claude_code", sessions: 1}, %{agent: "codex", sessions: 1, tokens: 42_165}] =
             Enum.sort_by(rows, & &1.agent)
  end
end
