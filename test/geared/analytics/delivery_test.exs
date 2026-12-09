defmodule Geared.Analytics.DeliveryTest do
  use Geared.DataCase, async: true, group: :pull_requests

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
    assert_in_delta d.lead_times.to_first_commit, 3.0, 0.05
    assert_in_delta d.lead_times.commit_to_pr, 1.0, 0.05
    assert_in_delta d.lead_times.pr_to_merge, 2.0, 0.01

    # The cost split has the numbers of the old repository and agent
    # tables (commit 12eb10b): s2 has no repository, so its $1.00 is
    # Unassigned, and the repository covers $2.00 of the $3.00.
    repos = Analytics.Delivery.cost_split(@all, "repo")
    assert repos.total == 3.0
    assert [%{name: "acme/api", sessions: 1, cost: 2.0}] = repos.allocation.rows
    assert repos.allocation.unassigned == 1.0
    assert_in_delta repos.allocation.coverage, 2 / 3, 1.0e-9
    agents = Analytics.Delivery.cost_split(@all, "agent").allocation
    assert [%{name: "claude_code", sessions: 2, cost: 3.0}] = agents.rows
    assert agents.unassigned == 0.0 and agents.coverage == 1.0
  end

  # A model request of `session` with a team and a person.
  defp request(session, id, cost, at, team, email) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("request_id", id),
                    attr("user.email", email),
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
  end

  test "a session without a commit takes the repository where it started" do
    started = DateTime.add(DateTime.utc_now(), -3, :hour)
    otel_session("s1", 2.0, 0, started)
    otel_session("s2", 1.0, 0, started)
    otel_session("s3", 4.0, 0, started)

    start = fn session, remote ->
      start = %{
        "session_id" => session,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{"claude_md" => "0123456789abcdef"}
      }

      Ingest.hook(start, %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => remote,
        "x-geared-time" => "#{DateTime.to_unix(started, :millisecond)}"
      })
    end

    # s1 starts in acme/web, with the repository name of a newer client.
    # s2 starts in acme/web too, with the remote of an older client, but commits to
    # acme/api, so the commit decides. s3 runs outside a GitHub repository.
    start.("s1", "github.com/acme/web")
    start.("s2", "git@github.com:acme/web.git")
    hook("s2", "git commit -m x", "[main a07bb86] x")
    start.("s3", "git@gitlab.com:acme/tools.git")

    assert Analytics.Delivery.split_session_costs(@all, "repo", "acme/web") == %{"s1" => 2.0}
    assert Analytics.Delivery.split_session_costs(@all, "repo", "acme/api") == %{"s2" => 1.0}

    split = Analytics.Delivery.cost_split(@all, "repo").allocation
    rows = Map.new(split.rows, &{&1.name, &1})
    assert %{sessions: 1, cost: 2.0} = rows["acme/web"]
    assert %{sessions: 1, cost: 1.0} = rows["acme/api"]
    assert split.unassigned == 4.0
    # The rows have the highest cost first.
    assert Enum.map(split.rows, & &1.name) == ["acme/web", "acme/api"]
  end

  test "counts the cost of the requests in the window, the same spend as the answer" do
    now = DateTime.utc_now()
    request("s1", "r1", 2.0, DateTime.add(now, -3 * 86_400), "platform", "ana@acme.dev")
    request("s1", "r2", 1.0, DateTime.add(now, -3600), "platform", "ana@acme.dev")
    request("s2", "r3", 4.0, DateTime.add(now, -3600), "growth", "bo@acme.dev")

    window = %{@all | since: DateTime.add(now, -86_400), until: now}

    # s1 also had a request of 2.0 three days ago, before the window. The
    # funnel and the split count only the 1.0 in the window, as the answer.
    for filters <- [%{window | teams: ["platform"]}, Map.put(window, :person, "ana@acme.dev")] do
      assert [%{sessions: 1, cost: 1.0} | _] = Analytics.delivery(filters).funnel

      assert %{total: 1.0, allocation: %{rows: [%{cost: 1.0}]}} =
               Analytics.Delivery.cost_split(filters, "agent")

      assert Analytics.headline(filters).cost == 1.0
    end

    assert [%{sessions: 2, cost: 5.0} | _] = Analytics.delivery(window).funnel
    assert Analytics.headline(window).cost == 5.0
  end

  test "the issue split divides the spend in the window across the issue keys of each session" do
    now = DateTime.utc_now()
    pr = &"https://github.com/acme/api/pull/#{&1}"

    # a has 2.0 before the window. In the window: a 3.0, b 1.0, c 0.5.
    request("a", "r0", 2.0, DateTime.add(now, -3 * 86_400), "platform", "ana@acme.dev")
    request("a", "r1", 3.0, DateTime.add(now, -3600), "platform", "ana@acme.dev")
    request("b", "r2", 1.0, DateTime.add(now, -3600), "platform", "ana@acme.dev")
    request("c", "r3", 0.5, DateTime.add(now, -3600), "platform", "ana@acme.dev")

    # a opens pull request 1 (two keys, merged) and 2 (no key). b links 1.
    # c opens nothing.
    hook("a", "gh pr create --fill", pr.(1))
    hook("a", "gh pr create --fill", pr.(2))
    hook("b", "gh pr create --fill", pr.(1))

    for {n, keys, state} <- [{1, ["ENG-1", "ENG-2"], "merged"}, {2, [], "closed"}] do
      Repo.insert!(%PullRequest{
        url: pr.(n),
        repo: "acme/api",
        number: n,
        state: state,
        issue_keys: keys,
        synced_at: DateTime.utc_now(:second)
      })
    end

    split =
      Analytics.Delivery.cost_split(
        %{@all | since: DateTime.add(now, -86_400), until: now},
        "issue"
      )

    # a splits 3.0 across ENG-1 and ENG-2, b splits 1.0. Pull request 2 has
    # no key, so it takes nothing. c is Unassigned. The rows and Unassigned
    # add up to the 4.5 of the window.
    assert split.total == 4.5

    assert [
             %{name: "ENG-1", sessions: 2, prs: 1, merged: 1, cost: 2.0},
             %{name: "ENG-2", sessions: 2, prs: 1, merged: 1, cost: 2.0}
           ] = split.allocation.rows

    assert split.allocation.unassigned == 0.5
  end
end
