defmodule Geared.SankeyAssertions do
  @moduledoc "Checks that a chart of `Geared.Analytics.Sankey` loses and adds nothing."

  import ExUnit.Assertions

  @doc """
  Every column sums to the total, and the links into and out of each node
  sum to its value.
  """
  def assert_conserved(%{columns: columns, links: links, total: total}) do
    assert total > 0

    for c <- columns do
      assert_in_delta Enum.sum_by(c.nodes, & &1.value), total, 1.0e-6, "column #{c.name}"
    end

    {first, last} = {hd(columns), List.last(columns)}

    for c <- columns, n <- c.nodes do
      into = for l <- links, l.to == n.id, do: l.value
      out = for l <- links, l.from == n.id, do: l.value
      if c != first, do: assert_in_delta(Enum.sum(into), n.value, 1.0e-6, "into #{n.id}")
      if c != last, do: assert_in_delta(Enum.sum(out), n.value, 1.0e-6, "out of #{n.id}")
    end
  end

  @doc "The value of each node of one column, by key."
  def column(%{columns: columns}, i),
    do: columns |> Enum.at(i) |> Map.get(:nodes) |> Map.new(&{&1.key, &1.value})
end
