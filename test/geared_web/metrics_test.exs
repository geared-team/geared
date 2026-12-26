defmodule GearedWeb.MetricsTest do
  use ExUnit.Case, async: true

  alias GearedWeb.Metrics

  test "interval labels preserve the sign near zero and distinguish an exact zero" do
    assert Metrics.interval_text(:human_time_per_delivery, {0.002, 1.09}) == "+0.2% to +109%"
    assert Metrics.interval_text(:delivery_rate, {-0.0003, 0}) == "−0.03 to 0 pts"
  end

  test "a rate changes in percentage points, and other values in percent" do
    assert Metrics.change(:tool_failure_rate, 0.06, 0.04).text == "↑ 2.0 pts"
    assert Metrics.change(:leverage, 0.18, 0.12).text == "↑ 50%"
    assert Metrics.change(:cost_per_change, 3.0, 4.0).text == "↓ 25%"
    assert Metrics.change(:leverage, 0.2, 0) == nil
    assert Metrics.change(:leverage, nil, 0.1) == nil
  end

  test "the verdict follows the direction, and is gray within noise or for a neutral metric" do
    evidence = [interval: {0.01, 0.1}]

    assert Metrics.change(:leverage, 0.18, 0.12, evidence).verdict == :better

    assert Metrics.change(:tool_failure_rate, 0.06, 0.04, interval: {0.01, 0.03}).verdict ==
             :worse

    assert Metrics.change(:cost_per_change, 3.0, 4.0, interval: {-2.0, -0.5}).verdict == :better

    # The interval includes 0, there is no interval, or a period has few events.
    assert Metrics.change(:leverage, 0.18, 0.12, interval: {-0.01, 0.1}).verdict == :noise
    assert Metrics.change(:leverage, 0.18, 0.12, interval: nil).verdict == :noise

    assert Metrics.change(:leverage, 0.18, 0.12, Keyword.put(evidence, :noise, true)).verdict ==
             :noise

    # Without the interval option, only the count gate applies.
    assert Metrics.change(:leverage, 0.18, 0.12).verdict == :better
    assert Metrics.change(:spend, 10.0, 5.0, evidence).verdict == :neutral

    assert Metrics.change_text(Metrics.change(:leverage, 0.18, 0.12, interval: nil)) ==
             "↑ 50%, within noise"

    assert Metrics.change_text(Metrics.change(:spend, 10.0, 5.0)) == "↑ 100%"
  end

  test "a value that Geared cannot know shows a dash, and a tiny ratio never shows zero" do
    assert Metrics.format(:cost_per_change, nil) == "–"
    assert Metrics.format(:leverage, 0.004) == "<0.01 / h"
    assert Metrics.format(:leverage, 0.0) == "0.00 / h"
    assert Metrics.format(:leverage, 0.126) == "0.13 / h"
  end

  test "money under one cent never shows $0.00, and an unknown cost shows the unpriced mark" do
    assert GearedWeb.Format.usd(0.0009) == "<$0.01"
    assert GearedWeb.Format.usd(0.01) == "$0.01"
    assert GearedWeb.Format.usd(0.0) == "$0.00"
    assert GearedWeb.Format.usd(nil) == "not priced"
  end

  test "a big number on a card has whole dollars from $1,000, and cents below" do
    assert Metrics.big(:spend, 8784.4) == "$8,784"
    assert Metrics.big(:spend, 1000.0) == "$1,000"
    assert Metrics.big(:spend, 999.5) == "$999.50"
    assert Metrics.big(:human_hours, 1200.0) == "1200.0 h"
    assert Metrics.big(:spend, nil) == "–"
  end

  test "the low confidence label counts the base of each metric" do
    row = %{deliveries: 12, autonomous_deliveries: 4, human_hours: 30.0, sized: 3}

    assert Metrics.low_confidence(:leverage, row) == {8, "changes"}
    assert Metrics.low_confidence(:cost_per_change, row) == nil
    assert Metrics.low_confidence(:median_size, row) == {3, "pull requests"}

    hours = %{row | autonomous_deliveries: 0, human_hours: 9.7}
    assert Metrics.low_confidence(:leverage, hours) == {9, "human hours"}
    assert Metrics.low_confidence_text(1, "changes") == "Low confidence: 1 change"
  end
end
