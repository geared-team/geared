defmodule Geared.Analytics.SlipFlowTest do
  use Geared.DataCase, async: true, group: :shared_keys

  alias Geared.{Analytics, Ingest}
  alias Geared.Analytics.SlipFlow

  @site "elixir-lang/elixir-lang.github.com"

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}

  # A session with one priced request that opened one pull request.
  defp session(id, cost, url) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", id),
                    attr("request_id", "r-#{id}"),
                    attr("cost_usd", cost)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    Ingest.hook(
      %{
        "session_id" => id,
        "tool_use_id" => "t-#{id}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{"x-geared-agent" => "claude_code"}
    )
  end

  defp pr(repo, number, attrs) do
    Geared.Fixtures.pull_request!(
      Map.merge(
        %{
          url: "https://github.com/#{repo}/pull/#{number}",
          repo: repo,
          number: number,
          opened_at: ~U[2026-11-21 09:00:00Z],
          synced_at: DateTime.utc_now(:second)
        },
        attrs
      )
    )
  end

  setup do
    merged = %{state: "merged", merged_at: ~U[2026-11-21 10:11:48Z]}

    session("s1", 4.0, "https://github.com/#{@site}/pull/1862")
    pr(@site, 1862, Map.put(merged, :commits_after_open, 0))
    session("s2", 3.0, "https://github.com/acme/api/pull/10")
    pr("acme/api", 10, Map.put(merged, :commits_after_open, 2))
    session("s3", 2.0, "https://github.com/acme/api/pull/11")
    pr("acme/api", 11, Map.put(merged, :commits_after_open, 0))
    session("s4", 1.0, "https://github.com/acme/api/pull/12")

    pr("acme/api", 12, %{
      state: "closed",
      closed_at: ~U[2026-11-22 10:00:00Z],
      commits_after_open: 1
    })

    # Not synced yet.
    session("s5", 1.0, "https://github.com/acme/api/pull/13")

    now = DateTime.utc_now()
    filters = %{since: DateTime.add(now, -86_400), until: now, teams: :all, agent: nil}
    %{flows: SlipFlow.flows(Analytics.outcomes(filters).rows)}
  end

  # The count of the flows for each key of column `i`.
  defp column(flows, i), do: Enum.frequencies_by(flows, &Enum.at(&1.keys, i))

  test "follows each pull request through its commits and its state", %{flows: flows} do
    assert Enum.count(flows) == 5
    assert column(flows, 1) == %{"first_pass" => 2, "follow_up" => 2, "unknown" => 1}
    assert column(flows, 2) == %{"merged" => 3, "closed" => 1, "open" => 1}
  end
end
