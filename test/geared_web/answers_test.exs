defmodule GearedWeb.AnswersTest do
  use ExUnit.Case, async: true

  alias GearedWeb.Answers

  @full %{otel_sessions: 4, with_hook: 4}

  defp numbers(overrides) do
    Map.merge(
      %{
        deliveries: 8,
        autonomous_deliveries: 0,
        human_hours: 4.0,
        spend: 400.0,
        ratio: 2.0,
        spend_per_delivery: 50.0,
        idle_share: 0.25,
        survival: 0.8,
        rework: 0.5,
        rejected: 0.1,
        median_size: 100,
        sized: 8
      },
      Map.new(overrides)
    )
  end

  defp context(github \\ :ok, coverage \\ @full), do: %{github: github, coverage: coverage}

  test "a full period gives a ratio, a cost per change and a survival, with changes" do
    a = Answers.answers(numbers([]), numbers(ratio: 1.0, spend_per_delivery: 100.0), context())

    assert a.ratio.value == "2.0 / h"
    assert a.ratio.sentence =~ "8 changes delivered for 4.0 h of human attention"
    assert a.ratio.delta == {"↑ 100%", :good}
    assert a.friction.value == "$50.00"
    assert a.friction.delta == {"↓ 50%", :good}
    assert a.slip.sentence =~ "80% of the merged agent code is still in the default branch"
  end

  test "the seat cost adds a full cost per change, and the value stays usage only" do
    a = Answers.answers(numbers([]), nil, Map.put(context(), :seat_cost, 200.0))

    assert a.friction.value == "$50.00"
    assert a.friction.seats == {:full, "$75.00"}
    assert a.friction.sentence =~ "Seats cost $200.00 in this period."
    assert a.friction.sentence =~ "Seats are 33% of the full cost."

    assert Answers.answers(numbers([]), nil, context()).friction.seats == :no_price
  end

  test "the median size warns when Leverage rose and the median fell by 25% or more" do
    before = numbers(ratio: 1.0, median_size: 100, sized: 10)
    size = fn now, previous -> Answers.answers(now, previous, context()).ratio.size end

    at_25 = size.(numbers(median_size: 75, sized: 10), before)
    assert at_25.value == "75 lines"
    assert at_25.delta == {"↓ 25%", :neutral}
    assert at_25.warning =~ "The median size fell by 25%"

    assert size.(numbers(median_size: 76, sized: 10), before).warning == nil
    assert size.(numbers(ratio: 1.0, median_size: 50, sized: 10), before).warning == nil
    assert size.(numbers(ratio: 0.5, median_size: 50, sized: 10), before).warning == nil
    assert %{delta: nil, warning: nil} = size.(numbers(median_size: 50, sized: 10), nil)
    assert size.(numbers(median_size: nil, sized: 0), before) == nil

    # Both medians need 10 pull requests with line counts.
    assert %{value: "50 lines", warning: nil} = size.(numbers(median_size: 50, sized: 9), before)
    assert size.(numbers(median_size: 50, sized: 10), %{before | sized: 9}).warning == nil
  end

  test "the ratio names the deliveries of autonomous sessions apart" do
    some = Answers.answers(numbers(autonomous_deliveries: 2, ratio: 1.5), nil, context())
    assert some.ratio.sentence =~ "6 changes delivered for 4.0 h"
    assert some.ratio.sentence =~ "Autonomous sessions delivered 2 changes more"

    all = Answers.answers(numbers(autonomous_deliveries: 8, ratio: nil), nil, context())
    assert all.ratio.value == "8 delivered"
    assert all.ratio.sentence =~ "all from autonomous sessions"
  end

  test "an unknown number says why, and never shows zero" do
    assert Answers.answers(numbers([]), nil, context(:no_token)).ratio.sentence =~
             "GEARED_GITHUB_TOKEN"

    none = numbers(deliveries: 0, ratio: nil, spend_per_delivery: nil)
    assert Answers.answers(none, nil, context(:no_links)).ratio.sentence =~ "Install the hook"

    no_merge =
      Answers.answers(numbers(deliveries: 0, ratio: nil, spend_per_delivery: nil), nil, context())

    assert no_merge.ratio.value == "–"
    assert no_merge.friction.sentence =~ "delivered no agent change"

    no_human = Answers.answers(numbers(human_hours: 0.0, ratio: nil), nil, context())
    assert no_human.ratio.value == "8 delivered"
    assert no_human.ratio.sentence =~ "no human time"

    no_cost = Answers.answers(numbers(spend: 0.0, spend_per_delivery: nil), nil, context())
    assert no_cost.friction.value == "–"

    nothing = Answers.answers(numbers(survival: nil, rework: nil, rejected: nil), nil, context())
    assert nothing.slip.value == "–"
  end

  test "the answers name the repositories with deployment data and the escape rule" do
    deployed =
      numbers(
        direct: 3,
        production: %{deliveries: 5, reached: 4, repos: ["acme/web"], repos_without: ["acme/api"]},
        escape: 0.25,
        escape_rules: %{production: 5, merge: 3}
      )

    a = Answers.answers(deployed, nil, context())
    assert a.ratio.sentence =~ "3 deliveries reached the default branch without a pull request"
    assert a.ratio.sentence =~ "4 of 5 changes in acme/web reached production"
    assert a.ratio.sentence =~ "1 other repository has no deployment data"
    assert a.friction.sentence =~ "4 of 5 changes in acme/web reached production"
    assert a.slip.sentence =~ "25% of the deliveries escaped: for the 5 in repositories"

    none =
      numbers(production: %{deliveries: 0, reached: 0, repos: [], repos_without: ["acme/api"]})

    assert Answers.answers(none, nil, context()).ratio.sentence =~ "cannot see which changes"

    merge_only = numbers(escape: 0.5, escape_rules: %{production: 0, merge: 2})

    assert Answers.answers(merge_only, nil, context()).slip.sentence =~
             "escaped: reverted, or failed the checks on the merge commit"
  end

  test "Slip compares the revert shares of agent and human changes only when both are known" do
    baseline = %{agent: %{reverted: 0.04}, human: %{reverted: 0.02}}
    a = Answers.answers(numbers([]), nil, Map.put(context(), :baseline, baseline))

    assert a.slip.sentence =~
             "Agent changes were reverted 4% of the time, human changes 2%."

    no_humans = %{agent: %{reverted: 0.04}, human: %{reverted: nil}}
    b = Answers.answers(numbers([]), nil, Map.put(context(), :baseline, no_humans))
    refute b.slip.sentence =~ "human"
  end

  test "Slip shows the escape rate, and a dash with a caveat when no change was delivered" do
    rules = %{production: 0, merge: 8}
    now = numbers(escape: 0.05, escape_rules: rules)
    a = Answers.answers(now, numbers(escape: 0.1, escape_rules: rules), context())

    assert a.slip.value == "5%"
    assert a.slip.sentence =~ "5% of the deliveries escaped"
    assert a.slip.delta

    b = Answers.answers(numbers(deliveries: 0), nil, context())
    assert b.slip.value == "–"
    assert b.slip.caveat =~ "no escape rate"
    assert b.slip.sentence =~ "80% of the merged agent code"
  end

  test "a hook missing on some machines adds a caveat, and no previous period gives no change" do
    a = Answers.answers(numbers([]), nil, context(:ok, %{otel_sessions: 4, with_hook: 3}))

    assert a.ratio.caveat =~ "Only 3 of 4"
    assert a.friction.caveat =~ "undercounted"
    assert a.ratio.delta == nil
  end
end
