defmodule Geared.Analytics.SlipFlowTest do
  # The deployments and the default branch of elixir-lang/elixir-lang.github.com
  # were recorded from the public GitHub API (see Geared.Outcomes.DeploymentsTest).
  # 329bb94 is the squash commit of pull request 1862, and it reached
  # production.
  use Geared.DataCase, async: true

  @moduletag :pull_requests

  import Geared.SankeyAssertions

  alias Geared.{Analytics, Ingest, Repo}
  alias Geared.Analytics.SlipFlow
  alias Geared.Outcomes.{Deployment, Deployments}

  @site "elixir-lang/elixir-lang.github.com"
  @squash "329bb94fae0f4b1ffe19d3b44c3738aeb9bac6c6"
  @fixtures "test/support/fixtures/github"

  defp fixture(name), do: "#{@fixtures}/#{name}.json" |> File.read!() |> Jason.decode!()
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

    # First pass, checks passed, reached production and held.
    session("s1", 4.0, "https://github.com/#{@site}/pull/1862")

    pr(
      @site,
      1862,
      Map.merge(merged, %{
        merge_commit_sha: @squash,
        commits_after_open: 0,
        merge_checks: "success"
      })
    )

    # Merge rule: failed checks are an escape.
    session("s2", 3.0, "https://github.com/acme/api/pull/10")

    pr(
      "acme/api",
      10,
      Map.merge(merged, %{merge_commit_sha: "a1", commits_after_open: 2, merge_checks: "failure"})
    )

    # Merge rule: reverted.
    session("s3", 2.0, "https://github.com/acme/api/pull/11")

    pr(
      "acme/api",
      11,
      Map.merge(merged, %{
        merge_commit_sha: "a2",
        commits_after_open: 0,
        merge_checks: "success",
        reverted_at: ~U[2026-11-22 10:00:00Z]
      })
    )

    session("s4", 1.0, "https://github.com/acme/api/pull/12")

    pr("acme/api", 12, %{
      state: "closed",
      closed_at: ~U[2026-11-22 10:00:00Z],
      commits_after_open: 1
    })

    # Not synced yet.
    session("s5", 1.0, "https://github.com/acme/api/pull/13")

    # Production rule: failed checks on the merge commit are no escape.
    session("s6", 5.0, "https://github.com/#{@site}/pull/1863")

    pr(
      @site,
      1863,
      Map.merge(merged, %{merge_commit_sha: "c3", commits_after_open: 1, merge_checks: "failure"})
    )

    Deployments.put_deployments(@site, fixture("elixir_site_deployments"), ["github-pages"])
    statuses = fixture("elixir_site_statuses")
    for d <- Repo.all(Deployment), do: Deployments.put_state(d, statuses["#{d.github_id}"])
    Deployments.put_links(@site, fixture("elixir_site_commits"))

    now = DateTime.utc_now()
    filters = %{since: DateTime.add(now, -86_400), until: now, teams: :all, agent: nil}
    %{flows: SlipFlow.flows(Analytics.outcomes(filters).rows)}
  end

  test "follows each pull request to its end by the escape rule of its repository", %{
    flows: flows
  } do
    chart = SlipFlow.chart(flows, :count)
    assert_conserved(chart)
    assert chart.total == 6.0

    assert column(chart, 1) == %{"first_pass" => 2.0, "follow_up" => 3.0, "unknown" => 1.0}
    assert column(chart, 2) == %{"merged" => 4.0, "closed" => 1.0, "open" => 1.0}

    assert column(chart, 3) == %{
             "checks_passed" => 2.0,
             "checks_failed" => 2.0,
             "not_merged" => 2.0
           }

    assert column(chart, 4) == %{
             "production" => 1.0,
             "not_deployed" => 1.0,
             "no_deploy_data" => 2.0,
             "not_merged" => 2.0
           }

    assert column(chart, 5) == %{
             "held" => 2.0,
             "reverted" => 1.0,
             "failed_checks" => 1.0,
             "not_merged" => 2.0
           }

    # The headline rule: the failed checks under the merge rule and the
    # revert escaped. The orange end nodes add up to the escapes.
    assert Enum.count(flows, & &1.merged) == 4
    assert Enum.count(flows, & &1.escaped) == 2

    waste = for c <- chart.columns, n <- c.nodes, n.tone == :waste, do: n
    assert waste |> Enum.map(& &1.key) |> Enum.sort() == ["failed_checks", "reverted"]
    assert Enum.sum_by(waste, & &1.value) == Enum.count(flows, & &1.escaped)
  end

  test "the dollar view has the same paths with the cost of each pull request", %{flows: flows} do
    chart = SlipFlow.chart(flows, :cost)
    assert_conserved(chart)
    assert_in_delta chart.total, 16.0, 1.0e-9

    assert column(chart, 5) == %{
             "held" => 9.0,
             "reverted" => 2.0,
             "failed_checks" => 3.0,
             "not_merged" => 2.0
           }
  end
end
