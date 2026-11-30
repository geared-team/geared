defmodule GearedWeb.FormatTest do
  use ExUnit.Case, async: true

  alias GearedWeb.Format

  test "usd groups the thousands and keeps the cents" do
    assert Format.usd(8783.8) == "$8,783.80"
    assert Format.usd(1_234_567.891) == "$1,234,567.89"
    assert Format.usd(999.999) == "$1,000.00"
    assert Format.usd(12.5) == "$12.50"
    assert Format.usd(-4321.0) == "-$4,321.00"
  end

  test "hours below a tenth do not read as zero" do
    assert GearedWeb.Metrics.hours(0.02) == "<0.1 h"
    assert GearedWeb.Metrics.hours(0) == "0.0 h"
    assert GearedWeb.Metrics.hours(766.54) == "766.5 h"
  end
end
