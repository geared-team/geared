defmodule Geared.Analytics.CostFlowTest do
  use Geared.DataCase, async: true, group: :pull_requests

  alias Geared.{Ingest, Repo}
  alias Geared.Analytics.CostFlow

  @sha "b07bb86e0c7a1d2e3f4a5b6c7d8e9f0a1b2c3d4e"
  @waste ~w(no_commit_code closed rewritten reverted)

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}

  defp log(name, session, at, attrs, team \\ "platform", person \\ "ana@acme.com") do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => name},
                  "attributes" => [
                    attr("session.id", session),
                    attr("user.email", person)
                    | Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp hook(session, command, stdout) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "#{session}-#{command}",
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

  # A session with one priced request, one call of `tool`, and optionally a
  # commit and pull requests.
  defp session(id, at, cost, tool, opts \\ []) do
    log("claude_code.api_request", id, at, request_id: "r-#{id}", cost_usd: cost)
    log("claude_code.tool_result", id, at, tool_name: tool, success: true, tool_use_id: "t-#{id}")
    if opts[:commit], do: hook(id, "git commit -m x", "[main b07bb86] x")

    for n <- Keyword.get(opts, :prs, []),
        do: hook(id, "gh pr create --fill #{n}", "https://github.com/acme/api/pull/#{n}")
  end

  defp pr(number, state, attrs \\ %{}) do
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
          closed_at: if(state != "open", do: DateTime.add(now, -3600)),
          additions: 10,
          synced_at: now
        },
        attrs
      )
    )
  end

  defp survival(pr, age, lines) do
    Repo.insert_all("pull_request_survival", [
      %{
        pull_request_id: pr.id,
        age_days: age,
        surviving_lines: lines,
        checked_at: DateTime.utc_now(:second)
      }
    ])
  end

  setup do
    at = DateTime.add(DateTime.utc_now(), -3600)

    # Merged, 8 of 10 lines still there after 30 days: $8 kept, $2 rewritten.
    session("c1", at, 10.0, "Edit", commit: true, prs: [1])
    # The 30-day check wins over the 7-day check.
    survival(pr(1, "merged"), 7, 10)
    survival(Repo.get_by!(Geared.Outcomes.PullRequest, number: 1), 30, 8)
    # Merged and reverted: the revert wins over the survival check.
    session("c2", at, 4.0, "Edit", commit: true, prs: [2])
    survival(pr(2, "merged", %{reverted_at: DateTime.utc_now(:second)}), 30, 10)
    # Code with no commit: waste.
    session("c3", at, 3.0, "Edit")
    # Research with no commit: not waste.
    session("r1", at, 2.0, "WebFetch")
    # Two pull requests, the cost split evenly: $3 closed, $3 open.
    session("c4", at, 6.0, "Edit", commit: true, prs: [3, 4])
    pr(3, "closed")
    pr(4, "open")
    # A commit without a pull request.
    session("c5", at, 1.0, "Edit", commit: true)
    # Merged, checked only after 90 days: not measured in the first 30 days.
    session("c6", at, 2.0, "Edit", commit: true, prs: [5])
    survival(pr(5, "merged"), 90, 1)

    %{
      filters: %{
        since: DateTime.add(at, -60),
        until: DateTime.utc_now(),
        teams: :all,
        agent: nil,
        person: nil
      }
    }
  end

  # The cost of the rows for each value of `field`.
  defp sums(rows, field) do
    rows
    |> Enum.group_by(&Map.fetch!(&1, field), & &1.cost)
    |> Map.new(fn {key, costs} -> {key, Enum.sum(costs)} end)
  end

  # The cost of each outcome and each state after the merge. The keys of
  # the two never meet.
  defp nodes(rows), do: Map.merge(sums(rows, :outcome), sums(rows, :after))

  test "waste needs the intent to write code", %{filters: f} do
    rows = CostFlow.rows(f)

    assert_in_delta Enum.sum_by(rows, & &1.cost), 28.0, 1.0e-9
    assert_in_delta Enum.sum_by(rows, & &1.cost), Geared.Analytics.total_spend(f), 1.0e-9
    assert sums(rows, :type) == %{"code" => 26.0, "research" => 2.0}
    assert sums(rows, :team) == %{"platform" => 28.0}

    outcomes = sums(rows, :outcome)
    assert outcomes["no_commit_code"] == 3.0
    assert outcomes["no_commit_other"] == 2.0
    assert outcomes["closed"] == 3.0
    assert outcomes["open"] == 3.0
    assert outcomes["commit_only"] == 1.0
    assert_in_delta outcomes["merged"], 16.0, 1.0e-9

    after_merge = sums(rows, :after)
    assert_in_delta after_merge["kept"], 8.0, 1.0e-9
    assert_in_delta after_merge["rewritten"], 2.0, 1.0e-9
    assert after_merge["reverted"] == 4.0
    assert after_merge["unmeasured"] == 2.0

    # Code with no commit $3, closed $3, rewritten $2, reverted $4.
    assert_in_delta CostFlow.waste(rows), 12.0, 1.0e-9
  end

  test "the sessions of a waste outcome add up to its cost", %{filters: f} do
    nodes = f |> CostFlow.rows() |> nodes()

    for kind <- @waste do
      sessions = CostFlow.sessions(f, kind)
      assert_in_delta Enum.sum_by(sessions, & &1.cost), nodes[kind], 1.0e-9
    end

    assert [%{session_id: "c3", type: "code", cost: 3.0}] = CostFlow.sessions(f, "no_commit_code")
    assert [%{session_id: "c4", cost: 3.0}] = CostFlow.sessions(f, "closed")
  end

  test "the waste finding opens the sessions of all the waste, with the same amount and share",
       %{filters: f} do
    filters = Map.merge(f, %{chosen_teams: nil, person: nil})
    %{waste: waste, total: total, share: share} = Geared.Analytics.waste(filters)
    assert_in_delta waste, 12.0, 1.0e-9
    assert_in_delta waste, Enum.sum_by(CostFlow.sessions(filters, "all"), & &1.cost), 1.0e-9

    finding =
      filters |> Geared.Analytics.findings() |> Enum.find(&(&1.id == "spend-no-lasting-code"))

    assert finding.title == "#{round(share * 100)}% of the spend left no lasting code"
    assert finding.detail =~ GearedWeb.Format.usd(total)
    assert URI.parse(finding.link).path == "/waste"
  end

  test "the waterfall steps are the outcomes and add up to the total", %{filters: f} do
    rows = CostFlow.rows(f)
    nodes = nodes(rows)
    steps = CostFlow.waterfall(rows, &"/waste?kind=#{&1}")
    by_key = Map.new(steps, &{&1.key, &1})

    assert Enum.map(steps, & &1.key) ==
             ~w(total no_commit_code closed reverted rewritten no_commit_other unknown kept)

    assert_in_delta by_key["total"].value, Enum.sum_by(rows, & &1.cost), 1.0e-9

    for key <- ~w(no_commit_code closed reverted rewritten no_commit_other) do
      assert_in_delta by_key[key].value, nodes[key], 1.0e-9
    end

    assert_in_delta by_key["unknown"].value,
                    nodes["open"] + nodes["commit_only"] + nodes["unmeasured"],
                    1.0e-9

    assert_in_delta by_key["kept"].value, nodes["kept"], 1.0e-9

    waste = for s <- steps, s.tone == :waste, do: s
    assert_in_delta Enum.sum_by(waste, & &1.value), CostFlow.waste(rows), 1.0e-9
    assert MapSet.new(waste, & &1.key) == MapSet.new(@waste)
    assert Enum.all?(waste, &(&1.href == "/waste?kind=#{&1.key}"))
    assert by_key["kept"].href == nil

    # Each step starts where the step before it ended.
    for {a, b} <- Enum.zip(Enum.slice(steps, 0..-3//1), Enum.slice(steps, 1..-2//1)),
        do: assert_in_delta(b.from, a.to, 1.0e-9)

    assert_in_delta Enum.at(steps, -2).to, by_key["kept"].value, 1.0e-9
  end
end
