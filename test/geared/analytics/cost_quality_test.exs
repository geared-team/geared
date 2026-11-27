defmodule Geared.Analytics.CostQualityTest do
  use Geared.DataCase, async: true

  @moduletag :pull_requests

  alias Geared.Ingest
  alias Geared.Analytics.CostQuality

  # `n` pull requests of one agent and repository: the first `merged` are
  # merged, the first `escaped` of those escaped, each with `cost`.
  defp prs(agent, repo, n, merged, escaped, cost) do
    for i <- 1..n do
      url = "https://github.com/#{repo}/pull/#{agent}-#{i}"
      row = %{url: url, repo: repo, agent: agent, sessions: ["#{agent}-#{i}"], cost: cost}
      {row, %{merged: i <= merged, escaped: i <= escaped}}
    end
  end

  defp quadrant(pairs, unit, models \\ %{}) do
    {rows, flows} = Enum.unzip(pairs)
    CostQuality.quadrant(rows, flows, unit, models)
  end

  test "a unit under the minimum is plotted with low confidence and stays out of the medians" do
    min = CostQuality.min_deliveries()

    pairs =
      prs("claude_code", "acme/api", min + 2, min, 1, 3.0) ++
        prs("codex", "acme/web", min, min, 0, 1.0) ++
        prs("gemini_cli", "acme/api", min - 1, min - 1, 5, 0.5)

    q = quadrant(pairs, :agent)

    # The closed pull requests count in the cost: 12 x $3 for 10 deliveries.
    assert [
             %{name: "claude_code", deliveries: ^min, escaped: 1, low_confidence: false} = claude,
             %{name: "codex", deliveries: ^min, escaped: 0, low_confidence: false} = codex,
             %{name: "gemini_cli", deliveries: 9, low_confidence: true, quadrant: nil} = gemini
           ] = q.plotted

    assert_in_delta claude.cost_per_delivery, 3.6, 1.0e-9
    assert_in_delta codex.cost_per_delivery, 1.0, 1.0e-9
    assert_in_delta gemini.cost_per_delivery, 0.5, 1.0e-9
    assert q.listed == []

    # Two units: the medians are the middle of the two, so one is cheap
    # and safe and one is costly and risky.
    assert_in_delta q.median_cost, 2.3, 1.0e-9
    assert_in_delta q.median_escape, 0.05, 1.0e-9
    assert codex.quadrant == {true, true}
    assert claude.quadrant == {false, false}
    assert CostQuality.quadrant_label(claude.quadrant) == "Costly and risky"

    # The units add up to the escaped and the merged pull requests.
    {_rows, flows} = Enum.unzip(pairs)
    units = q.plotted ++ q.listed
    assert Enum.sum_by(units, & &1.escaped) == Enum.count(flows, & &1.escaped)
    assert Enum.sum_by(units, & &1.deliveries) == Enum.count(flows, & &1.merged)
  end

  test "a unit at the median is cheap and safe, also with a median escape rate of zero" do
    min = CostQuality.min_deliveries()

    q =
      quadrant(
        prs("a", "acme/a", min, min, 0, 1.0) ++
          prs("b", "acme/b", min, min, 0, 2.0) ++ prs("c", "acme/c", min, min, 2, 3.0),
        :repository
      )

    assert q.median_escape == 0.0
    assert_in_delta q.median_cost, 2.0, 1.0e-9

    assert Map.new(q.plotted, &{&1.name, &1.quadrant}) == %{
             "acme/a" => {true, true},
             "acme/b" => {true, true},
             "acme/c" => {false, false}
           }
  end

  test "a unit without cost or without deliveries is listed, not plotted" do
    min = CostQuality.min_deliveries()
    q = quadrant(prs("a", "acme/a", min, min, 0, nil) ++ prs("b", "acme/b", 3, 0, 0, 1.0), :agent)

    assert q.plotted == []
    assert q.median_cost == nil
    assert Enum.map(q.listed, & &1.name) |> Enum.sort() == ["a", "b"]
  end

  test "one plotted unit has no other side, so there is no split" do
    min = CostQuality.min_deliveries()
    q = quadrant(prs("a", "acme/a", min, min, 1, 2.0), :agent)

    assert [%{name: "a", quadrant: nil}] = q.plotted
    assert {q.median_cost, q.median_escape} == {nil, nil}
  end

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}

  defp request(session, at, model, cost) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    Enum.map(
                      [
                        "session.id": session,
                        request_id: "#{session}-#{model}-#{cost}",
                        model: model,
                        cost_usd: cost
                      ],
                      fn {k, v} -> attr(k, v) end
                    )
                }
              ]
            }
          ]
        }
      ]
    })
  end

  test "a pull request counts for the model with the most spend in its sessions" do
    at = DateTime.add(DateTime.utc_now(), -3600)
    request("s1", at, "claude-sonnet-4-5", 2.0)
    request("s1", at, "claude-haiku-4-5", 0.5)
    request("s2", at, "claude-haiku-4-5", 1.0)
    request("s2", at, "claude-opus-4-1", 1.2)

    filters = %{
      since: DateTime.add(at, -60),
      until: DateTime.utc_now(),
      teams: :all,
      agent: nil,
      person: nil
    }

    rows = [
      %{url: "u1", sessions: ["s1"]},
      # Over both sessions: haiku $1.50, sonnet $2.00, opus $1.20.
      %{url: "u2", sessions: ["s1", "s2"]},
      %{url: "u3", sessions: ["s2"]},
      %{url: "u4", sessions: ["none"]}
    ]

    assert CostQuality.main_models(filters, rows) == %{
             "u1" => "claude-sonnet-4-5",
             "u2" => "claude-sonnet-4-5",
             "u3" => "claude-opus-4-1"
           }
  end

  # A session with one priced request that opened pull request `n` in `repo`.
  defp linked_session(n, repo, cost) do
    at = DateTime.add(DateTime.utc_now(), -3600)
    request("s#{n}", at, "claude-sonnet-4-5", cost)

    Ingest.hook(
      %{
        "session_id" => "s#{n}",
        "tool_use_id" => "t#{n}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/#{repo}/pull/#{n}"}
      },
      %{"x-geared-agent" => "claude_code"}
    )
  end

  defp merged_pr(n, repo, attrs) do
    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(
      Map.merge(
        %{
          url: "https://github.com/#{repo}/pull/#{n}",
          repo: repo,
          number: n,
          state: "merged",
          opened_at: DateTime.add(now, -7200),
          merged_at: DateTime.add(now, -1800),
          synced_at: now
        },
        attrs
      )
    )
  end

  test "through the outcome rows: the minimum, the escapes and the cost of each repository" do
    min = CostQuality.min_deliveries()

    # acme/api: the minimum of merged pull requests, one reverted, $2 each.
    for n <- 1..min do
      linked_session(n, "acme/api", 2.0)
      reverted = if n == 1, do: DateTime.utc_now(:second)
      merged_pr(n, "acme/api", %{reverted_at: reverted})
    end

    # acme/web: one merged pull request fewer than the minimum.
    for n <- 101..(100 + min - 1) do
      linked_session(n, "acme/web", 1.0)
      merged_pr(n, "acme/web", %{})
    end

    f = %{
      since: DateTime.add(DateTime.utc_now(), -86_400),
      until: DateTime.utc_now(),
      teams: :all,
      agent: nil,
      person: nil
    }

    rows = Geared.Analytics.outcomes(f).rows
    flows = Geared.Analytics.SlipFlow.flows(rows)
    q = CostQuality.quadrant(rows, flows, :repository)

    assert [%{name: "acme/api", deliveries: ^min, escaped: 1} = api | _] = q.plotted
    assert_in_delta api.escape, 1 / min, 1.0e-9
    assert_in_delta api.cost_per_delivery, 2.0, 1.0e-9
    few = min - 1
    assert [%{name: "acme/web", deliveries: ^few, low_confidence: true}] = tl(q.plotted)
    assert Enum.sum_by(q.plotted ++ q.listed, & &1.escaped) == Enum.count(flows, & &1.escaped)
  end
end
