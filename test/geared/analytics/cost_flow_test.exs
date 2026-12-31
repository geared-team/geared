defmodule Geared.Analytics.CostFlowTest do
  use Geared.DataCase, async: true, group: :shared_keys

  alias Geared.Ingest
  alias Geared.Analytics.CostFlow

  @sha "b07bb86e0c7a1d2e3f4a5b6c7d8e9f0a1b2c3d4e"
  @waste ~w(no_commit_code closed)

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

  setup do
    at = DateTime.add(DateTime.utc_now(), -3600)

    # Merged: not waste.
    session("c1", at, 4.0, "Edit", commit: true, prs: [1])
    pr(1, "merged")
    # Code with no commit: waste.
    session("c3", at, 5.0, "Edit")
    # Research with no commit: not waste.
    session("r1", at, 2.0, "WebFetch")
    # Two pull requests, the cost split evenly: $3 closed, $3 open.
    session("c4", at, 6.0, "Edit", commit: true, prs: [3, 4])
    pr(3, "closed")
    pr(4, "open")
    # A commit without a pull request.
    session("c5", at, 1.0, "Edit", commit: true)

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

  test "search and pagination retain spend in the remainder and count shared sessions once", %{
    filters: f
  } do
    for {dimension, search, offset} <- [
          {:team, "", 0},
          {:person, "", 0},
          {:session, "", 1},
          {:session, "c4", 0}
        ] do
      rows = CostFlow.paths(f, dimension, search, offset, 1)
      assert_in_delta Enum.sum_by(rows, & &1.amount), 18.0, 1.0e-9
      assert_in_delta Enum.sum_by(Enum.filter(rows, & &1.merged), & &1.amount), 4.0, 1.0e-9

      if search == "c4" do
        assert [%{name: "c4", amount: amount}] = Enum.filter(rows, & &1.shown)
        assert_in_delta amount, 6.0, 1.0e-9
      end
    end
  end

  test "waste needs the intent to write code", %{filters: f} do
    rows = CostFlow.rows(f)

    assert_in_delta Enum.sum_by(rows, & &1.cost), 18.0, 1.0e-9
    assert_in_delta Enum.sum_by(rows, & &1.cost), Geared.Analytics.total_spend(f), 1.0e-9
    assert sums(rows, :type) == %{"code" => 16.0, "research" => 2.0}
    assert sums(rows, :team) == %{"platform" => 18.0}

    assert sums(rows, :outcome) == %{
             "merged" => 4.0,
             "no_commit_code" => 5.0,
             "no_commit_other" => 2.0,
             "closed" => 3.0,
             "open" => 3.0,
             "commit_only" => 1.0
           }

    # Code with no commit $5 and closed $3.
    assert_in_delta CostFlow.waste(rows), 8.0, 1.0e-9
  end

  test "outcome drills split PR costs but count each session once in the total", %{filters: f} do
    rows = CostFlow.outcomes(f)
    assert %{sessions: 5, cost: 18.0} = rows["total"]
    assert %{sessions: 2, cost: 4.0} = rows["in_progress"]
    assert %{sessions: 1, cost: 3.0} = rows["closed"]
    assert %{sessions: 1, cost: 4.0} = rows["merged"]
    assert %{sessions: 1, cost: 5.0} = rows["no_commit_code"]
    assert %{sessions: 1, cost: 2.0} = rows["no_commit_other"]

    for {key, row} <- rows do
      sessions = CostFlow.sessions(f, key)
      assert length(sessions) == row.sessions
      assert_in_delta Enum.sum_by(sessions, & &1.cost), row.cost, 1.0e-9
    end
  end

  test "the sessions of a waste outcome add up to its cost", %{filters: f} do
    nodes = f |> CostFlow.rows() |> sums(:outcome)

    for kind <- @waste do
      sessions = CostFlow.sessions(f, kind)
      assert_in_delta Enum.sum_by(sessions, & &1.cost), nodes[kind], 1.0e-9
    end

    assert [%{session_id: "c3", type: "code", cost: 5.0}] = CostFlow.sessions(f, "no_commit_code")
    assert [%{session_id: "c4", cost: 3.0}] = CostFlow.sessions(f, "closed")
  end

  test "the waste finding opens the sessions of all the waste, with the same amount and share",
       %{filters: f} do
    filters = Map.merge(f, %{chosen_teams: nil, person: nil})
    %{waste: waste, total: total, share: share} = Geared.Analytics.waste(filters)
    assert_in_delta waste, 8.0, 1.0e-9
    assert_in_delta waste, Enum.sum_by(CostFlow.sessions(filters, "all"), & &1.cost), 1.0e-9

    finding =
      filters |> Geared.Analytics.findings() |> Enum.find(&(&1.id == "spend-never-reached-main"))

    assert finding.title ==
             "#{round(share * 100)}% of token cost came from work that did not reach main"

    assert finding.detail =~ GearedWeb.Format.usd(total)
    assert URI.parse(finding.link).path == "/waste"
  end
end
