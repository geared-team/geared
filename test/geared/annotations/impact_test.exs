defmodule Geared.Annotations.ImpactTest do
  use Geared.DataCase, async: true

  alias Geared.{Ingest, Repo}
  alias Geared.Analytics.TeamWeeks
  alias Geared.Annotations.{Annotation, Impact}

  @week 7 * 86_400

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  defp change(id, team, at), do: %Annotation{id: id, team: team, at: at, title: "change #{id}"}

  describe "comparison teams" do
    setup do
      at = ~U[2026-11-01 09:00:00Z]
      %{at: at, span: {DateTime.add(at, -3 * @week), DateTime.add(at, 3 * @week)}}
    end

    test "are the visible teams without the team of the change", %{at: at, span: span} do
      assert Impact.comparison_teams(change(1, "web", at), ~w(api web data), [], span) ==
               ~w(api data)
    end

    test "leave out a team with its own change in the weeks, but not one with a change outside them",
         %{at: at, span: span} do
      others = [
        change(2, "api", DateTime.add(at, @week)),
        change(3, "data", DateTime.add(at, -5 * @week)),
        change(4, nil, DateTime.add(at, @week))
      ]

      assert Impact.comparison_teams(change(1, "web", at), ~w(api web data), others, span) ==
               ~w(data)
    end
  end

  test "weeks: complete weeks only, at most 6 on each side" do
    at = ~U[2026-11-01 09:00:00Z]
    now = DateTime.add(at, 2 * @week + 3600)

    assert Impact.weeks(at, DateTime.add(at, -20 * @week), now) == {:ok, -6, 1}
    assert Impact.weeks(at, DateTime.add(at, -2 * @week - 60), now) == {:ok, -2, 1}
    assert Impact.weeks(at, DateTime.add(at, -60), now) == {:error, :no_before}

    assert Impact.weeks(at, DateTime.add(at, -20 * @week), DateTime.add(at, 6 * 86_400)) ==
             {:error, :not_started}
  end

  # One session with 15 minutes of human time, and a second session of the
  # same team with `merged` agent pull requests that merge in the same week.
  # The hook keeps a time only within 30 days, so the links are in a session
  # without a prompt: their time does not change the human time.
  defp week_of_work(team, week, merged, anchor) do
    at = DateTime.add(anchor, week * @week + 7200)
    id = "#{team}-#{week}"

    record = fn session, name, time, extra ->
      %{
        "timeUnixNano" => nanos(time),
        "body" => %{"stringValue" => "claude_code.#{name}"},
        "attributes" =>
          [attr("session.id", session), attr("user.email", "#{team}@acme.com")] ++ extra
      }
    end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                record.(id, "user_prompt", at, [attr("prompt_length", "40")]),
                record.(id, "api_request", DateTime.add(at, 900), [
                  attr("request_id", "r-#{id}"),
                  attr("cost_usd", "6.0")
                ]),
                record.("#{id}-pr", "api_request", DateTime.add(at, 60), [
                  attr("request_id", "r-#{id}-pr"),
                  attr("cost_usd", "0.0")
                ])
              ]
            }
          ]
        }
      ]
    })

    for n <- 1..merged//1 do
      number = 100 * (week + 10) + n
      url = "https://github.com/acme/#{team}/pull/#{number}"

      Ingest.hook(
        %{
          "session_id" => "#{id}-pr",
          "tool_use_id" => "t-#{id}-#{n}",
          "tool_input" => %{"command" => "gh pr create --fill"},
          "tool_response" => %{"stdout" => url}
        },
        %{"x-geared-agent" => "claude_code"}
      )

      Geared.Fixtures.pull_request!(%{
        url: url,
        repo: "acme/#{team}",
        number: number,
        state: "merged",
        opened_at: DateTime.add(at, 3600),
        merged_at: DateTime.add(at, 7200),
        closed_at: DateTime.add(at, 7200),
        synced_at: DateTime.utc_now(:second)
      })
    end
  end

  setup do
    # The change was 3 weeks and 2 hours ago. The data starts 4 weeks before
    # it, so 3 complete weeks are before and 3 after.
    anchor = TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -3 * @week - 7200))

    # Per 15 minutes of human time: platform goes from 1 to 3 deliveries,
    # the comparison teams from 2 to 3. The true effect on Leverage is
    # (3 - 1) * 4 - (3 - 2) * 4 = +4 per hour.
    for week <- -4..2 do
      week_of_work("platform", week, if(week < 0, do: 1, else: 3), anchor)
      week_of_work("data", week, if(week < 0, do: 2, else: 3), anchor)
      week_of_work("mobile", week, if(week < 0, do: 2, else: 3), anchor)
    end

    annotation = Repo.insert!(%Annotation{at: anchor, title: "Opus 5.5", team: "platform"})
    %{annotation: annotation}
  end

  test "the estimate finds the known effect against the comparison teams", %{annotation: a} do
    result = Impact.estimate(a, %{teams: :all, visible: []}, [a])

    assert %{status: :ok, team: "platform", control: ["data", "mobile"], weeks: weeks} = result
    assert weeks == Enum.to_list(-3..2)

    leverage = Enum.find(result.metrics, &(&1.key == :leverage))
    assert %{status: :ok, effect: effect, low: low, high: high} = leverage
    assert_in_delta effect, 4.0, 1.0e-9
    assert low <= 4.0 and high >= 4.0

    assert leverage.counts == %{
             treated_before: 3,
             treated_after: 3,
             control_before: 6,
             control_after: 6
           }

    # The comparison line, moved to the level of platform before the
    # change, shows where platform would be without the change.
    assert %{treated: 12.0, control: 12.0, expected: expected} = List.last(leverage.series)
    assert_in_delta expected, 8.0, 1.0e-9

    # Cost: $6 for 1 then 3 deliveries, against $6 for 2 then 3.
    cost = Enum.find(result.metrics, &(&1.key == :cost))
    assert_in_delta cost.effect, 2.0 - 6.0 - (2.0 - 3.0), 1.0e-9
  end

  test "a lead gets no comparison from teams outside their teams", %{annotation: a} do
    result = Impact.estimate(a, %{teams: ["platform", "data"], visible: []}, [a])

    assert %{status: :ok, control: ["data"]} = result
    assert %{status: :small, effect: nil, control_teams: 1} = hd(result.metrics)
  end

  test "a change for all teams has no comparison group", %{annotation: a} do
    assert %{status: :all_teams} =
             Impact.estimate(%{a | team: nil}, %{teams: :all, visible: []}, [])
  end
end
