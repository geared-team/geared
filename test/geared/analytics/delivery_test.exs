defmodule Geared.Analytics.DeliveryTest do
  use Geared.DataCase, async: true

  alias Geared.{Analytics, Ingest}
  alias Geared.Outcomes.PullRequest

  @all %{
    since: ~U[1970-01-01 00:00:00Z],
    until: ~U[2100-01-01 00:00:00Z],
    teams: :all,
    agent: nil
  }
  @sha "a07bb86e93222e276ea5f7b40607a5ed925b2f96"

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(%DateTime{} = t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # A Claude Code session through OpenTelemetry: one priced request and,
  # when `commits` is above 0, the commit count metric.
  defp otel_session(id, cost, commits, started) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(started),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", id),
                    attr("request_id", "req-#{id}"),
                    attr("model", "claude-sonnet-5-5"),
                    attr("cost_usd", "#{cost}")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    if commits > 0 do
      Ingest.ingest("metrics", %{
        "resourceMetrics" => [
          %{
            "scopeMetrics" => [
              %{
                "metrics" => [
                  %{
                    "name" => "claude_code.commit.count",
                    "sum" => %{
                      "aggregationTemporality" => 1,
                      "dataPoints" => [
                        %{
                          "timeUnixNano" => nanos(started),
                          "asInt" => "#{commits}",
                          "attributes" => [attr("session.id", id)]
                        }
                      ]
                    }
                  }
                ]
              }
            ]
          }
        ]
      })
    end
  end

  defp hook(session, command, stdout) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "toolu_#{System.unique_integer([:positive])}",
        "tool_input" => %{"command" => command},
        "tool_response" => %{"stdout" => stdout}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "git@github.com:acme/api.git",
        "x-geared-head" => @sha
      }
    )
  end

  test "follows sessions from OpenTelemetry and hooks to a merged pull request" do
    started = DateTime.add(DateTime.utc_now(), -3, :hour)

    # Session s1 has the hook: it commits and opens a pull request. Session
    # s2 also commits, but sends no hook call.
    otel_session("s1", 2.0, 1, started)
    otel_session("s2", 1.0, 1, started)
    hook("s1", "git commit -m x", "[main a07bb86] x")
    hook("s1", "gh pr create --fill", "https://github.com/acme/api/pull/5")

    Repo.insert!(%PullRequest{
      url: "https://github.com/acme/api/pull/5",
      repo: "acme/api",
      number: 5,
      state: "merged",
      opened_at: DateTime.truncate(DateTime.add(DateTime.utc_now(), 1, :hour), :second),
      merged_at: DateTime.truncate(DateTime.add(DateTime.utc_now(), 3, :hour), :second),
      commit_shas: [@sha],
      synced_at: DateTime.utc_now(:second)
    })

    d = Analytics.delivery(@all)

    assert Enum.map(d.funnel, &{&1.sessions, &1.cost}) == [{2, 3.0}, {1, 2.0}, {1, 2.0}, {1, 2.0}]
    assert d.coverage == %{otel_sessions: 2, with_hook: 1}

    assert [
             %{
               repo: "acme/api",
               sessions: 1,
               commits: 1,
               prs: 1,
               merged: 1,
               merge_rate: 1.0,
               cost: 2.0
             }
           ] =
             d.repos

    assert [%{agent: "claude_code", sessions: 2, committed: 1, prs: 1}] = d.agents
    assert_in_delta d.lead_times.to_first_commit, 3.0, 0.05
    assert_in_delta d.lead_times.commit_to_pr, 1.0, 0.05
    assert_in_delta d.lead_times.pr_to_merge, 2.0, 0.01
  end
end
