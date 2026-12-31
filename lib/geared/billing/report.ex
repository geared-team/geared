defmodule Geared.Billing.Report do
  @moduledoc "Summarizes provider charges by category and keeps USD and credits separate."

  def summarize(rows) do
    for {unit, group} <- Enum.group_by(rows, & &1.unit), do: {unit, totals(group)}
  end

  defp totals(rows) do
    totals =
      Enum.reduce(rows, %{}, fn row, totals ->
        Map.update(totals, row.category, row.amount, &Decimal.add(&1, row.amount))
      end)

    %{
      total: Enum.reduce(Map.values(totals), Decimal.new(0), &Decimal.add/2),
      categories: Enum.sort_by(totals, &elem(&1, 1), {:desc, Decimal})
    }
  end
end
