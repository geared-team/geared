defmodule Geared.Annotations.ImpactTest do
  use Geared.DataCase, async: true, group: :pull_requests

  import Geared.Fixtures, only: [week_of_work: 4]

  alias Geared.Repo
  alias Geared.Analytics.TeamWeeks
  alias Geared.Annotations.{Annotation, Impact}

  @week 7 * 86_400

  defp change(id, team, at), do: %Annotation{id: id, team: team, at: at, title: "change #{id}"}

  describe "comparison teams" do
    setup do
      at = ~U[2026-11-01 09:00:00Z]
      %{at: at, span: {DateTime.add(at, -3 * @week), DateTime.add(at, 3 * @week)}}
    end

    test "are the visible teams without the team of the change, and none for a change for all teams",
         %{at: at, span: span} do
      assert Impact.comparison_teams(change(1, "web", at), ~w(api web data), [], span) ==
               ~w(api data)

      assert Impact.comparison_teams(change(1, nil, at), ~w(api web data), [], span) == []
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

  describe "the method of a metric" do
    # Platform goes from 1, 2, 3 to 4, 6, 8: +4 against its own weeks. The
    # comparison teams stay flat at 5, so the comparison also gives +4.
    defp rows(team, values),
      do: for({v, w} <- Enum.zip(values, -3..2), do: %{team: team, week: w, leverage: v})

    setup do
      %{treated: rows("platform", [1.0, 2.0, 3.0, 4.0, 6.0, 8.0]), flat: List.duplicate(5.0, 6)}
    end

    test "is the comparison with 2 comparison teams", %{treated: treated, flat: flat} do
      m = Impact.metric(treated, rows("data", flat) ++ rows("mobile", flat), :leverage, -3..2)

      assert %{method: :comparison, status: :ok} = m
      assert_in_delta m.effect, 4.0, 1.0e-9
      assert %{control: 5.0, expected: 2.0} = List.last(m.series)
    end

    test "is own history with 1 comparison team, with a band over the weeks",
         %{treated: treated, flat: flat} do
      m = Impact.metric(treated, rows("data", flat), :leverage, -3..2)

      assert %{method: :own_history, status: :ok, control_teams: 1} = m
      assert_in_delta m.effect, 4.0, 1.0e-9
      assert m.low < 4.0 and 4.0 < m.high
      assert {m.mean_before, m.mean_after} == {2.0, 6.0}
      assert Enum.all?(m.series, &(&1.control == nil and &1.expected == nil))
    end

    test "is not enough data with fewer than 3 calendar weeks before the change, also with more team weeks",
         %{treated: treated} do
      m =
        Impact.metric(Enum.drop(treated, 1) ++ rows("web", [1.0, 2.0, 3.0]), [], :leverage, -3..2)

      assert %{method: nil, status: :small, effect: nil} = m
      assert m.counts.treated_before == 5
      assert m.own_weeks == %{before: 2, after: 3}
    end

    test "own history takes the shift within each team, so the team mix does not move it" do
      # Both teams go up by 2. Web has a value only in week -1 and in the
      # first 2 weeks after, at a level of 100. The pooled means would give
      # (10 * 3 + 102 * 2) / 5 - (10 * 3 + 100) / 4 = +14.3.
      treated =
        rows("platform", [10.0, 10.0, 10.0, 12.0, 12.0, 12.0]) ++
          [%{team: "web", week: -1, leverage: 100.0}] ++
          for(w <- 0..1, do: %{team: "web", week: w, leverage: 102.0})

      m = Impact.metric(treated, [], :leverage, -3..2)

      assert %{method: :own_history, own_weeks: %{before: 3, after: 3}} = m
      assert_in_delta m.effect, 2.0, 1.0e-9
      assert m.low <= 2.0 and 2.0 <= m.high

      # The lines of the chart: the team means, platform with 6 team weeks
      # and web with 3.
      assert_in_delta m.mean_before, (6 * 10.0 + 3 * 100.0) / 9, 1.0e-9
      assert_in_delta m.mean_after - m.mean_before, 2.0, 1.0e-9
    end
  end

  setup do
    # The change was 3 weeks and 2 hours ago. The data starts 4 weeks before
    # it, so 3 complete weeks are before and 3 after.
    anchor = TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -3 * @week - 7200))

    # Per 30 minutes of human time (the lead-in and 15 minutes of the
    # turn): platform goes from 1 to 3 deliveries, the comparison teams
    # from 2 to 3. The true effect on Leverage is (3 - 1) * 2 - (3 - 2) * 2
    # = +2 per hour.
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
    assert %{method: :comparison, status: :ok, effect: effect, low: low, high: high} = leverage
    assert_in_delta effect, 2.0, 1.0e-9
    assert low <= 2.0 and high >= 2.0

    assert leverage.counts == %{
             treated_before: 3,
             treated_after: 3,
             control_before: 6,
             control_after: 6
           }

    # The comparison line, moved to the level of platform before the
    # change, shows where platform would be without the change.
    assert %{treated: 6.0, control: 6.0, expected: expected} = List.last(leverage.series)
    assert_in_delta expected, 4.0, 1.0e-9

    # Cost: $6 for 1 then 3 deliveries, against $6 for 2 then 3.
    cost = Enum.find(result.metrics, &(&1.key == :cost))
    assert_in_delta cost.effect, 2.0 - 6.0 - (2.0 - 3.0), 1.0e-9
  end

  test "a lead with one comparison team gets own history, without teams outside their teams",
       %{annotation: a} do
    result = Impact.estimate(a, %{teams: ["platform", "data"], visible: []}, [a])

    assert %{status: :ok, control: ["data"]} = result

    # Platform alone: 2 deliveries per hour before, 6 after. $6 for 1
    # delivery before, for 3 after.
    [leverage, cost, _slip] = result.metrics

    assert %{method: :own_history, control_teams: 1, mean_before: 2.0, mean_after: 6.0} =
             leverage

    assert_in_delta leverage.effect, 4.0, 1.0e-9
    assert_in_delta cost.effect, 2.0 - 6.0, 1.0e-9
  end

  test "a change for all teams gets own history over all teams", %{annotation: a} do
    result = Impact.estimate(%{a | team: nil}, %{teams: :all, visible: []}, [])

    assert %{status: :ok, team: nil, control: []} = result

    # Deliveries per hour, 3 weeks before and 3 after: platform 2 then 6
    # (+4), data and mobile 4 then 6 (+2). Each team has 6 team weeks.
    leverage = hd(result.metrics)

    assert %{
             method: :own_history,
             counts: %{treated_before: 9, treated_after: 9},
             own_weeks: %{before: 3, after: 3}
           } = leverage

    assert_in_delta leverage.effect, (4.0 + 2.0 + 2.0) / 3, 1.0e-9
  end
end
