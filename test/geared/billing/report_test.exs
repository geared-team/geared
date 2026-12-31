defmodule Geared.Billing.ReportTest do
  use ExUnit.Case, async: true

  alias Geared.Billing.Report

  test "ranks categories by their combined amount within each unit" do
    reports =
      Report.summarize([
        %{unit: :usd, category: "Input", amount: Decimal.new("9.90")},
        %{unit: :usd, category: "Output", amount: Decimal.new("9.99")},
        %{unit: :credits, category: "Input", amount: Decimal.new("1.3375")},
        %{unit: :usd, category: "Input", amount: Decimal.new("0.20")}
      ])

    assert Decimal.equal?(reports[:credits].total, "1.3375")
    assert Decimal.equal?(reports[:usd].total, "20.09")
    assert [{"Input", input}, {"Output", output}] = reports[:usd].categories
    assert Decimal.equal?(input, "10.10")
    assert Decimal.equal?(output, "9.99")
  end
end
