defmodule Geared.Analytics.StatsTest do
  use ExUnit.Case, async: true

  alias Geared.Analytics.Stats

  test "the mean and median distinguish empty lists and odd and even sample sizes" do
    assert Stats.mean([]) == nil
    assert Stats.median([]) == nil

    assert Stats.mean([9, 1, 2]) == 4.0
    assert Stats.median([9, 1, 2]) === 2

    assert Stats.mean([9, 1, 2, 5]) == 4.25
    assert Stats.median([9, 1, 2, 5]) == 3.5
  end

  # Team weeks of two groups. The comparison teams shift by +0.2 after the
  # change, the teams with the change by +0.5, so the true effect is +0.3.
  defp groups(noise) do
    wiggle = fn base -> for i <- 0..5, do: base + noise * (rem(i * 5, 7) - 3) / 3 end

    %{
      treated_before: wiggle.(1.0),
      treated_after: wiggle.(1.5),
      control_before: wiggle.(0.8) ++ wiggle.(1.2),
      control_after: wiggle.(1.0) ++ wiggle.(1.4)
    }
  end

  test "the difference in differences finds a known effect, and its band holds it" do
    assert_in_delta Stats.did(groups(0.0)), 0.3, 1.0e-12

    %{effect: effect, low: low, high: high} = Stats.bootstrap(groups(0.05), &Stats.did/1)
    assert_in_delta effect, 0.3, 1.0e-9
    assert low < 0.3 and 0.3 < high
    assert low > 0
  end

  test "a shock that hits both groups gives no effect" do
    shock = groups(0.05)
    shock = %{shock | treated_after: Enum.map(shock.treated_before, &(&1 + 0.4))}
    shock = %{shock | control_after: Enum.map(shock.control_before, &(&1 + 0.4))}

    %{effect: effect, low: low, high: high} = Stats.bootstrap(shock, &Stats.did/1)
    assert_in_delta effect, 0.0, 1.0e-9
    assert low < 0 and high > 0
  end

  test "the bootstrap gives the same band at each run, and an empty group gives no effect" do
    assert Stats.bootstrap(groups(0.05), &Stats.did/1) ==
             Stats.bootstrap(groups(0.05), &Stats.did/1)

    assert %{effect: nil} = Stats.bootstrap(%{groups(0.0) | control_after: []}, &Stats.did/1)
  end
end
