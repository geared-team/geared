defmodule Geared.Analytics.OverviewTest do
  use Geared.DataCase, async: true

  @moduletag :pull_requests

  alias Geared.{Analytics, Ingest}
  alias Geared.Outcomes.PullRequest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session: a human prompt, a priced request and the Stop
  # hook `human_seconds` later, and the team and person in the resource.
  defp session(id, team, email, cost, human_seconds, at) do
    resource = %{"attributes" => [attr("team.name", team)]}
    common = [attr("session.id", id), attr("user.email", email)]

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => resource,
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => common ++ [attr("prompt_length", "40")]
                },
                %{
                  "timeUnixNano" => nanos(DateTime.add(at, trunc(human_seconds))),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    common ++ [attr("request_id", "r-#{id}"), attr("cost_usd", "#{cost}")]
                }
              ]
            }
          ]
        }
      ]
    })

    Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, %{
      "x-geared-agent" => "claude_code",
      "x-geared-time" => "#{DateTime.to_unix(at) + trunc(human_seconds)}"
    })
  end

  defp opened(session, number) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/acme/api/pull/#{number}"}
      },
      %{"x-geared-agent" => "claude_code"}
    )
  end

  defp pr(number, state, attrs) do
    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(
      Map.merge(
        %{
          url: "https://github.com/acme/api/pull/#{number}",
          repo: "acme/api",
          number: number,
          state: state,
          opened_at: DateTime.add(now, -86_400),
          merged_at: if(state == "merged", do: DateTime.add(now, -3600)),
          closed_at: DateTime.add(now, -3600),
          synced_at: now
        },
        attrs
      )
    )
  end

  setup do
    at = DateTime.add(DateTime.utc_now(), -3 * 3600)
    # Platform: a turn of 2 h with no human action after the prompt, so
    # 15 min of human time (`Geared.Analytics.Timing`), $30, two merged
    # pull requests.
    session("p1", "platform", "ana@acme.com", 30.0, 7200.0, at)
    # Data: a turn of 1 h, so 15 min of human time, $10, one closed pull
    # request.
    session("d1", "data", "bo@acme.com", 10.0, 3600.0, at)
    opened("p1", 1)
    opened("p1", 2)
    opened("d1", 3)
    pr(1, "merged", %{additions: 10, surviving_lines: 9, commits_after_open: 0})
    pr(2, "merged", %{additions: 10, surviving_lines: 7, commits_after_open: 2})
    pr(3, "closed", %{})

    %{
      filters: %{since: DateTime.add(at, -60), until: DateTime.utc_now(), teams: :all, agent: nil}
    }
  end

  test "computes ratio, spend per change and slip in total and by team", %{filters: filters} do
    o = Analytics.overview(filters)

    assert %{deliveries: 2, spend: 40.0} = o.total
    assert_in_delta o.total.human_hours, 0.5, 0.001
    assert_in_delta o.total.ratio, 4.0, 0.001
    assert o.total.spend_per_delivery == 20.0
    assert o.total.survival == 0.8
    assert o.total.rework == 0.5
    assert_in_delta o.total.rejected, 1 / 3, 0.001

    platform = Enum.find(o.teams, &(&1.team == "platform"))
    data = Enum.find(o.teams, &(&1.team == "data"))
    assert %{deliveries: 2, spend_per_delivery: 15.0} = platform
    assert %{deliveries: 0, ratio: nil, spend_per_delivery: nil, rejected: 1.0} = data

    # The team filter keeps only the deliveries of that team.
    assert %{deliveries: 0} = Analytics.overview(%{filters | teams: ["data"]}).total
  end

  test "the median size counts the merged pull requests with line counts", %{filters: filters} do
    # The setup pull requests have no deletions yet, so no line counts.
    assert %{median_size: nil, sized: 0} = Analytics.overview(filters).total

    Repo.update_all(from(p in PullRequest, where: p.number == 1), set: [deletions: 2])
    assert %{median_size: 12.0, sized: 1} = Analytics.overview(filters).total

    Repo.update_all(from(p in PullRequest, where: p.number == 2), set: [deletions: 30])
    o = Analytics.overview(filters)
    assert %{median_size: 26.0, sized: 2} = o.total
    assert %{median_size: nil, sized: 0} = Enum.find(o.teams, &(&1.team == "data"))
  end

  test "a delivery of an autonomous session is not in the ratio", %{filters: filters} do
    # A claude -p run: Claude Code sends query_source sdk and no human time.
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(DateTime.add(DateTime.utc_now(), -3600)),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", "ci1"),
                    attr("user.email", "ana@acme.com"),
                    attr("request_id", "r-ci1"),
                    attr("cost_usd", "5.0"),
                    attr("query_source", "sdk")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    opened("ci1", 4)
    pr(4, "merged", %{additions: 500, deletions: 0})

    total = Analytics.overview(filters).total

    # The median size counts the deliveries of Leverage only.
    assert %{deliveries: 3, autonomous_deliveries: 1, sized: 0} = total
    assert_in_delta total.ratio, 4.0, 0.001
    assert total.spend_per_delivery == 15.0

    assert Analytics.mode_split(filters, total) == %{
             interactive: %{sessions: 2, spend: 40.0, deliveries: 2},
             autonomous: %{sessions: 1, spend: 5.0, deliveries: 1}
           }
  end

  test "escape counts merged pull requests that were reverted or failed the merge checks", %{
    filters: filters
  } do
    Repo.update_all(from(p in PullRequest, where: p.number == 1), set: [merge_checks: "failure"])
    Repo.update_all(from(p in PullRequest, where: p.number == 2), set: [merge_checks: "success"])
    assert Analytics.overview(filters).total.escape == 0.5

    Repo.update_all(from(p in PullRequest, where: p.number == 2),
      set: [reverted_at: DateTime.utc_now(:second)]
    )

    assert Analytics.overview(filters).total.escape == 1.0
  end

  test "review load counts reviews, the wait for the first one and the busiest reviewer", %{
    filters: filters
  } do
    opened = DateTime.add(DateTime.utc_now(:second), -86_400)

    Repo.update_all(from(p in PullRequest, where: p.number == 1),
      set: [
        opened_at: opened,
        reviews: 2,
        reviewers: ["jo"],
        changes_requested: 1,
        first_review_at: DateTime.add(opened, 4 * 3600)
      ]
    )

    Repo.update_all(from(p in PullRequest, where: p.number in [2, 3]),
      set: [
        opened_at: opened,
        reviews: 1,
        reviewers: ["jo", "al"],
        changes_requested: 0,
        first_review_at: DateTime.add(opened, 2 * 3600)
      ]
    )

    r = Analytics.outcomes(filters).reviews

    assert r.prs == 3
    assert_in_delta r.per_pr, 4 / 3, 0.001
    assert {r.top_reviewer, r.top_share} == {"jo", 1.0}
    assert_in_delta r.changes_requested, 1 / 3, 0.001
    assert r.median_hours_to_first == 2.0
  end

  test "people lists each person with sessions, in name order", %{filters: filters} do
    p = Analytics.people(filters)

    assert p.active == 2

    assert [%{person: "ana@acme.com", sessions: 1, team: "platform"}, %{person: "bo@acme.com"}] =
             p.people

    assert Enum.sum_by(p.weekly, &elem(&1, 1)) >= 2
  end
end
