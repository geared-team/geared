defmodule Geared.Analytics.StatsTest do
  use ExUnit.Case, async: true

  alias Geared.Analytics.Stats

  test "ranks give equal values their average rank" do
    assert Stats.ranks([10, 30, 20, 30]) == [1.0, 3.5, 2.0, 3.5]
  end

  test "spearman: a monotone relation is 1, ties keep their rank, no variation has no rho" do
    assert %{rho: rho, n: 5} = Stats.spearman(for x <- 1..5, do: {x, x * x})
    assert_in_delta rho, 1.0, 1.0e-12

    # x ranks 1, 2, 3.5, 3.5, 5 against y ranks 5..1.
    assert_in_delta Stats.spearman([{1, 5}, {2, 4}, {3, 3}, {3, 2}, {4, 1}]).rho, -0.9747, 1.0e-4

    assert %{rho: nil, low: nil} = Stats.spearman([{1, 1}, {1, 2}, {1, 3}, {1, 4}])
  end

  test "the interval of spearman gets narrower with more team weeks and includes rho" do
    pairs = fn n -> for i <- 1..n, do: {i, i + rem(i * 7, 11)} end
    small = Stats.spearman(pairs.(12))
    large = Stats.spearman(pairs.(120))

    assert small.low < small.rho and small.rho < small.high
    assert large.high - large.low < small.high - small.low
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

  test "the smoother follows a straight line exactly" do
    points = for x <- 1..30, do: {x * 1.0, 2.0 * x + 1}
    [a, b] = Stats.loess(points, [5.0, 20.5])
    assert_in_delta a, 11.0, 1.0e-9
    assert_in_delta b, 42.0, 1.0e-9

    [%{low: low, high: high, y: y}] = Stats.loess_band(points, [10.0], 50)
    assert_in_delta y, 21.0, 1.0e-9
    assert_in_delta low, 21.0, 1.0e-6
    assert_in_delta high, 21.0, 1.0e-6
  end
end
