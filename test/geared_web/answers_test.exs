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
    now = numbers(deliveries: 20, human_hours: 10.0)
    before = %{now | ratio: 1.0, spend_per_delivery: 100.0}
    intervals = %{leverage: {0.5, 1.5}, cost_per_change: {-70.0, -30.0}}
    a = Answers.answers(now, before, Map.put(context(), :intervals, intervals))

    assert a.ratio.value == "2.00 / h"
    assert a.ratio.sentence =~ "20 changes delivered for 10.0 h of human attention"
    assert a.ratio.change == %{text: "↑ 100%", verdict: :better}
    assert a.ratio.low_confidence == nil
    assert a.friction.value == "$50.00"
    assert a.friction.change == %{text: "↓ 50%", verdict: :better}
    assert a.slip.sentence =~ "80% of the merged agent code is still in the default branch"
  end

  test "a change is within noise when its interval includes 0 or a period has few events" do
    now = numbers(deliveries: 20, human_hours: 10.0)
    before = %{now | ratio: 1.0}

    change = fn now, before, intervals ->
      Answers.answers(now, before, Map.put(context(), :intervals, intervals)).ratio.change
    end

    assert change.(now, before, %{leverage: {-0.2, 1.5}}).verdict == :noise
    assert change.(now, before, %{}).verdict == :noise
    assert change.(now, %{before | deliveries: 9}, %{leverage: {0.5, 1.5}}).verdict == :noise

    few = Answers.answers(numbers([]), nil, context())
    assert few.ratio.low_confidence == {8, "deliveries"}
    assert few.friction.low_confidence == {8, "deliveries"}

    short = Answers.answers(numbers(deliveries: 20, human_hours: 9.5), nil, context())
    assert short.ratio.low_confidence == {9, "human hours"}
    assert short.friction.low_confidence == nil
  end

  test "the median size warns when Leverage rose and the median fell by 25% or more" do
    before = numbers(ratio: 1.0, median_size: 100, sized: 10)
    size = fn now, previous -> Answers.answers(now, previous, context()).ratio.size end

    at_25 = size.(numbers(median_size: 75, sized: 10), before)
    assert at_25.value == "75 lines"
    assert at_25.change == %{text: "↓ 25%", verdict: :neutral}
    assert at_25.warning =~ "The median size fell by 25%"

    assert size.(numbers(median_size: 76, sized: 10), before).warning == nil
    assert size.(numbers(ratio: 1.0, median_size: 50, sized: 10), before).warning == nil
    assert size.(numbers(ratio: 0.5, median_size: 50, sized: 10), before).warning == nil
    assert %{change: nil, warning: nil} = size.(numbers(median_size: 50, sized: 10), nil)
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
    assert all.ratio.low_confidence == nil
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
    assert no_merge.friction.value == "–"
    assert no_merge.friction.sentence =~ "Agents spent $400.00 and delivered no agent change"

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
    assert a.slip.change == %{text: "↓ 5.0 pts", verdict: :noise}

    b = Answers.answers(numbers(deliveries: 0), nil, context())
    assert b.slip.value == "–"
    assert b.slip.caveat =~ "no escape rate"
    assert b.slip.sentence =~ "80% of the merged agent code"
  end

  test "a hook missing on some machines adds a caveat, and no previous period gives no change" do
    a = Answers.answers(numbers([]), nil, context(:ok, %{otel_sessions: 4, with_hook: 3}))

    assert a.ratio.caveat =~ "Only 3 of 4"
    assert a.friction.caveat =~ "undercounted"
    assert a.ratio.change == nil
  end

  describe "the overall answer" do
    # 20 deliveries in each period, so only the interval decides the verdict.
    defp overall(before, intervals) do
      now = numbers(deliveries: 20, human_hours: 10.0, escape: 0.05)
      before = Map.merge(%{now | escape: 0.1}, before)

      answers = Answers.answers(now, before, Map.put(context(), :intervals, intervals))
      Answers.overall(now, answers)
    end

    test "leads with the three totals and the cost of each change, then the ratios that moved" do
      o = overall(%{ratio: 1.0}, %{leverage: {0.5, 1.5}})

      assert o.tone == :better

      assert o.text ==
               "Agents delivered 20 changes for $400.00 and 10.0 h of your people. That is $50.00 for each change. Compared with the period before: more changes per human hour. The cost per change and the reverted or failed share moved too little to be sure."

      assert overall(%{spend_per_delivery: 25.0}, %{cost_per_change: {0.5, 1.5}}).tone == :worse
    end

    test "says mixed when one ratio got better and another got worse, and names only the ratios with a change in noise" do
      o =
        overall(%{ratio: 1.0, spend_per_delivery: 25.0}, %{
          leverage: {0.5, 1.5},
          cost_per_change: {0.5, 1.5}
        })

      assert o.tone == :mixed

      assert o.text =~
               "Compared with the period before: more changes per human hour and a higher cost per change. The reverted or failed share moved too little to be sure."

      noise = overall(%{ratio: 1.0}, %{})
      assert noise.tone == :noise

      assert noise.text =~
               "Compared with the period before, the changes per human hour, the cost per change and the reverted or failed share moved too little to be sure."

      # A ratio without a value in the period before has no change, so the
      # sentence does not name it.
      no_before = overall(%{ratio: nil}, %{})

      assert no_before.text =~
               "Compared with the period before, the cost per change and the reverted or failed share moved too little to be sure."
    end

    test "without a delivery, says what Spend and Human time were and names the next step" do
      none = numbers(deliveries: 0, ratio: nil, spend_per_delivery: nil)
      overall = &Answers.overall(none, Answers.answers(none, nil, context(&1)))

      no_token = overall.(:no_token)
      assert no_token.tone == :none

      assert no_token.text ==
               "Agents used $400.00 and 4.0 h of your people. Set GEARED_GITHUB_TOKEN, so Geared can see which agent pull requests merged."

      assert overall.(:no_links).text =~
               "of your people. No agent pull request is linked yet. Install the hook"

      refute overall.(:ok).text =~ "–"
    end
  end
end
