defmodule Geared.Analytics.Allocation do
  @moduledoc """
  The rule of every allocation table (spend by team, repository, agent or
  model): the rows end with an Unassigned row for the spend that the
  dimension does not cover, and the table shows the share of the spend that
  the rows cover. The rows and the Unassigned row add up to the total of
  the page.

  A row with the key nil is spend without a value of the dimension, so it
  is part of Unassigned. A row without a cost (nil) adds nothing. The rows
  and the total come from different sums, so they can differ by float
  rounding in both directions. A rest below a billionth of the total is
  that rounding: Unassigned is 0 and the coverage is 100%.
  """

  @doc """
  Splits `rows` into the rows with a key and the Unassigned spend of
  `total`. `key` and `cost` read the key and the cost of a row. Returns
  `%{rows, unassigned, coverage}`: `coverage` is the share of `total` in
  the rows with a key, nil when `total` is 0.
  """
  def split(rows, total, key, cost) do
    assigned = Enum.filter(rows, &(key.(&1) != nil))
    covered = Enum.sum_by(assigned, &(cost.(&1) || 0))

    rest = total - covered
    unassigned = if rest > total * 1.0e-9, do: rest, else: 0.0

    %{
      rows: assigned,
      unassigned: unassigned,
      coverage: if(total > 0, do: 1 - unassigned / total)
    }
  end
end
