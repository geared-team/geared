defmodule Geared.Analytics.CostLinesTest do
  use Geared.DataCase, async: true, group: :pull_requests

  alias Geared.Analytics
  alias Geared.Analytics.CostLines

  @access %{teams: :all, chosen_teams: nil, person: nil, agent: nil, visible: :all}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp request(session, email, team, model, cost, at) do
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => if(team, do: [attr("team.name", team)], else: [])},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    [
                      attr("session.id", session),
                      attr("request_id", "r-#{session}-#{DateTime.to_unix(at)}"),
                      attr("model", model),
                      attr("cost_usd", "#{cost}"),
                      attr("input_tokens", "1000")
                    ] ++ if(email, do: [attr("user.email", email)], else: [])
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp commit(session, repo, sha) do
    Geared.Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{sha}",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main #{sha}] x"}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "git@github.com:#{repo}.git",
        "x-geared-head" => sha <> "e93222e276ea5f7b40607a5ed925b2f96"
      }
    )
  end

  # Noon on the 15th of the month `n` months before this one, in UTC.
  defp mid_month(n) do
    d = Date.utc_today() |> Date.beginning_of_month() |> Date.shift(month: -n)
    DateTime.new!(%{d | day: 15}, ~T[12:00:00], "Etc/UTC")
  end

  test "the months of every split add up to the spend of each month" do
    # One session in two repositories over two months, one without a
    # person, team or repository, and a model without a list price.
    request("s1", "ana@acme.com", "web", "claude-sonnet-5-5", 1 / 3, mid_month(2))
    request("s1", "ana@acme.com", "web", "claude-sonnet-5-5", 2.0, mid_month(1))
    commit("s1", "acme/api", "a07bb86")
    commit("s1", "acme/web", "b07bb86")
    request("s2", nil, nil, "mystery-model", 0.7, mid_month(1))
    request("s3", "bo@acme.com", "api", "claude-opus-5-5", 5.0, mid_month(14))

    filters = Map.merge(@access, %{since: DateTime.utc_now(), until: DateTime.utc_now()})

    for dim <- ~w(person team agent model repo issue) do
      m = CostLines.by_month(filters, dim)

      # The month 14 months ago is outside the last 12 months.
      assert m.months ==
               Enum.map(
                 [mid_month(2), mid_month(1)],
                 &Date.beginning_of_month(DateTime.to_date(&1))
               )

      for month <- m.months do
        until = month |> Date.shift(month: 1) |> DateTime.new!(~T[00:00:00], "Etc/UTC")
        since = DateTime.new!(month, ~T[00:00:00], "Etc/UTC")
        spend = Analytics.headline(%{filters | since: since, until: until}).cost

        assert_in_delta m.total.costs[month], spend, 1.0e-9, dim
        rows = for r <- m.rows, c = r.costs[month], do: c
        assert_in_delta Enum.sum(rows), spend, 1.0e-9, dim
      end
    end

    repos = CostLines.by_month(filters, "repo").rows
    [m2, m1] = CostLines.by_month(filters, "repo").months

    assert %{name: "acme/api", costs: %{^m2 => a2, ^m1 => a1}} =
             Enum.find(repos, &(&1.name == "acme/api"))

    assert_in_delta a2, 1 / 6, 1.0e-9
    assert_in_delta a1, 1.0, 1.0e-9
    assert %{name: nil, costs: costs} = List.last(repos)
    assert costs == %{m1 => 0.7}
  end
end
