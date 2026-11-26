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
        rejected: 0.1
      },
      Map.new(overrides)
    )
  end

  defp context(github \\ :ok, coverage \\ @full), do: %{github: github, coverage: coverage}

  test "a full period gives a ratio, a cost per change and a survival, with changes" do
    a = Answers.answers(numbers([]), numbers(ratio: 1.0, spend_per_delivery: 100.0), context())

    assert a.ratio.value == "2.0 / h"
    assert a.ratio.sentence =~ "8 changes merged for 4.0 h of human attention"
    assert a.ratio.delta == {"↑ 100%", :good}
    assert a.friction.value == "$50.00"
    assert a.friction.delta == {"↓ 50%", :good}
    assert a.slip.sentence =~ "80% of the merged agent code is still in the default branch"
  end

  test "the ratio names the deliveries of autonomous sessions apart" do
    some = Answers.answers(numbers(autonomous_deliveries: 2, ratio: 1.5), nil, context())
    assert some.ratio.sentence =~ "6 changes merged for 4.0 h"
    assert some.ratio.sentence =~ "Autonomous sessions merged 2 changes more"

    all = Answers.answers(numbers(autonomous_deliveries: 8, ratio: nil), nil, context())
    assert all.ratio.value == "8 merged"
    assert all.ratio.sentence =~ "all from autonomous sessions"
  end

  test "an unknown number says why, and never shows zero" do
    assert Answers.answers(numbers([]), nil, context(:no_token)).ratio.sentence =~
             "GEARED_GITHUB_TOKEN"

    assert Answers.answers(numbers([]), nil, context(:no_links)).ratio.sentence =~
             "Install the hook"

    no_merge =
      Answers.answers(numbers(deliveries: 0, ratio: nil, spend_per_delivery: nil), nil, context())

    assert no_merge.ratio.value == "–"
    assert no_merge.friction.sentence =~ "no agent pull request merged"

    no_human = Answers.answers(numbers(human_hours: 0.0, ratio: nil), nil, context())
    assert no_human.ratio.value == "8 merged"
    assert no_human.ratio.sentence =~ "no human active time"

    no_cost = Answers.answers(numbers(spend: 0.0, spend_per_delivery: nil), nil, context())
    assert no_cost.friction.value == "–"

    nothing = Answers.answers(numbers(survival: nil, rework: nil, rejected: nil), nil, context())
    assert nothing.slip.value == "–"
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

  test "a hook missing on some machines adds a caveat, and no previous period gives no change" do
    a = Answers.answers(numbers([]), nil, context(:ok, %{otel_sessions: 4, with_hook: 3}))

    assert a.ratio.caveat =~ "Only 3 of 4"
    assert a.friction.caveat =~ "undercounted"
    assert a.ratio.delta == nil
  end
end
