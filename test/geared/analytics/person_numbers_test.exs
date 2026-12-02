defmodule Geared.Analytics.PersonNumbersTest do
  use Geared.DataCase, async: true, group: :pull_requests

  alias Geared.{Analytics, Ingest}
  alias Geared.Analytics.{Overview, People, Timing}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session: a human prompt, a priced request and the Stop
  # hook `human_seconds` later. A session without `email` has no person.
  defp session(id, team, email, cost, human_seconds, at) do
    common = [attr("session.id", id)] ++ if(email, do: [attr("user.email", email)], else: [])

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => common ++ [attr("prompt_length", "40")]
                },
                %{
                  "timeUnixNano" => nanos(DateTime.add(at, human_seconds)),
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

    stop(id, DateTime.add(at, human_seconds))
  end

  defp stop(id, at) do
    Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, %{
      "x-geared-agent" => "claude_code",
      "x-geared-time" => "#{DateTime.to_unix(at)}"
    })
  end

  defp merged(session, number) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/acme/api/pull/#{number}"}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/#{number}",
      repo: "acme/api",
      number: number,
      state: "merged",
      additions: 10,
      surviving_lines: 8,
      commits_after_open: 0,
      opened_at: DateTime.add(now, -86_400),
      merged_at: DateTime.add(now, -3600),
      closed_at: DateTime.add(now, -3600),
      synced_at: now
    })
  end

  setup do
    at = DateTime.add(DateTime.utc_now(:second), -3 * 3600)
    # Each turn is shorter than the in-turn cap of human time. Each session
    # also has the 15 minutes before its prompt.
    # Platform: ana 10 min, $30, 2 pull requests. cy 200 s, $12, 1 pull request.
    session("a1", "platform", "ana@acme.com", 30.0, 600, at)
    session("c1", "platform", "cy@acme.com", 12.0, 200, at)
    # Data: bo 450 s, $10, no delivery. A session without a person: 300 s, $2.
    session("b1", "data", "bo@acme.com", 10.0, 450, at)
    session("n1", "data", nil, 2.0, 300, at)
    merged("a1", 1)
    merged("a1", 2)
    merged("c1", 3)

    %{
      filters: %{
        since: DateTime.add(at, -3600),
        until: DateTime.utc_now(),
        teams: :all,
        agent: nil
      }
    }
  end

  test "each person has the numbers of the overview with a person filter", %{filters: filters} do
    rows = Overview.by_person(filters)

    assert rows |> Enum.map(& &1.person) |> Enum.sort_by(&(&1 || "~")) ==
             ["ana@acme.com", "bo@acme.com", "cy@acme.com", nil]

    for row <- rows, row.person do
      total = Analytics.overview(Map.put(filters, :person, row.person)).total

      assert Map.delete(row, :person) == Map.drop(total, [:team, :days, :repos, :escapes]),
             row.person
    end

    ana = Enum.find(rows, &(&1.person == "ana@acme.com"))
    assert %{deliveries: 2, spend: 30.0, spend_per_delivery: 15.0} = ana
    # 2 changes in 900 + 600 s.
    assert_in_delta ana.ratio, 4.8, 0.001
  end

  test "the people add up to the total and to a team, but the ratios do not average", %{
    filters: filters
  } do
    for f <- [filters, %{filters | teams: ["platform"]}] do
      rows = Overview.by_person(f)
      total = Analytics.overview(f).total
      assert Enum.sum_by(rows, & &1.deliveries) == total.deliveries
      assert_in_delta Enum.sum_by(rows, & &1.spend), total.spend, 1.0e-9
      assert_in_delta Enum.sum_by(rows, & &1.human_hours), total.human_hours, 1.0e-9
    end

    platform = Overview.by_person(%{filters | teams: ["platform"]})
    total = Analytics.overview(%{filters | teams: ["platform"]}).total

    # ana: 2 changes in 1,500 s, 4.8 / h. cy: 1 change in 1,100 s, 3.27 / h.
    # The team: 3 changes in 2,600 s, 4.15 / h, not the mean of 4.04 / h.
    assert_in_delta total.ratio, 3 / (2600 / 3600), 0.001
    mean = Enum.sum_by(platform, & &1.ratio) / length(platform)
    assert_in_delta mean, (4.8 + 3600 / 1100) / 2, 0.001
  end

  test "the human seconds of the people and of the sessions without a person add up", %{
    filters: filters
  } do
    human = Timing.human_seconds(filters)

    assert human.people == %{
             "ana@acme.com" => 1500.0,
             "cy@acme.com" => 1100.0,
             "bo@acme.com" => 1350.0,
             nil => 1200.0
           }

    assert human.total == 5150.0

    # Pat works for two teams in two sessions at the same time: the union
    # counts the 1,200 s of the first session inside the 1,300 s of the
    # second one once.
    at = DateTime.add(DateTime.utc_now(:second), -2 * 3600)
    session("p1", "platform", "pat@acme.com", 1.0, 300, at)
    session("p2", "data", "pat@acme.com", 1.0, 400, at)
    human = Timing.human_seconds(filters)
    assert human.people["pat@acme.com"] == 1300.0

    # The people page gives the same human time to the supervision load.
    load = Geared.Analytics.Supervision.load(filters)
    assert Geared.Analytics.Supervision.load(filters, human) == load
    assert Enum.find(load, &(&1.person == "cy@acme.com")).human_hours * 3600 == 1100.0
  end

  test "a person from the hook rows only gets the deliveries of their sessions", %{
    filters: filters
  } do
    at = DateTime.add(DateTime.utc_now(), -2 * 3600)

    # Cursor sends the person in its hooks and no OpenTelemetry rows.
    Ingest.hook(
      %{
        "session_id" => "cur1",
        "hook_event_name" => "UserPromptSubmit",
        "prompt_origin" => "human",
        "user_email" => "dee@acme.com"
      },
      %{
        "x-geared-agent" => "cursor",
        "x-geared-time" => "#{DateTime.to_unix(at)}",
        "x-geared-team" => "platform"
      }
    )

    stop("cur1", DateTime.add(at, 600))
    merged("cur1", 9)

    dee = Enum.find(Overview.by_person(filters), &(&1.person == "dee@acme.com"))
    assert %{deliveries: 1} = dee
    assert dee.human_hours > 0
  end

  test "a ratio from few deliveries or few hours is a small sample" do
    row = %{deliveries: 10, autonomous_deliveries: 0, human_hours: 10.0, sized: 10}
    assert People.small_sample(row) == %{leverage: false, cost: false, slip: false, size: false}

    assert People.small_sample(%{row | deliveries: 9}) == %{
             leverage: true,
             cost: true,
             slip: true,
             size: false
           }

    # Autonomous deliveries count for Cost and Slip, not for Leverage.
    assert People.small_sample(%{row | deliveries: 12, autonomous_deliveries: 3}) ==
             %{leverage: true, cost: false, slip: false, size: false}

    assert People.small_sample(%{row | human_hours: 9.9}).leverage

    # The median size counts only the pull requests with line counts.
    assert People.small_sample(%{row | deliveries: 20, sized: 9}) ==
             %{leverage: false, cost: false, slip: false, size: true}
  end

  test "the previous window is empty when the data does not cover it", %{filters: filters} do
    rows = People.numbers(filters)
    assert Enum.all?(rows, &is_nil(&1.previous))
    assert %{sessions: 1, small: %{cost: true}} = Enum.find(rows, &(&1.person == "ana@acme.com"))
  end
end
