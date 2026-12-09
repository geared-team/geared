defmodule Geared.Analytics.AllocationTest do
  use ExUnit.Case, async: true

  alias Geared.Analytics.Allocation

  test "a float rest is no Unassigned spend, and a real cent is" do
    # The values of the demo data: the total and the sum of the people
    # differ only by float rounding.
    split =
      Allocation.split([{"ana", 8222.1282557}], 8222.128255700007, &elem(&1, 0), &elem(&1, 1))

    assert split.unassigned == 0.0
    assert split.coverage == 1.0

    split = Allocation.split([{"ana", 9.99}, {nil, 0.01}], 10.0, &elem(&1, 0), &elem(&1, 1))
    assert_in_delta split.unassigned, 0.01, 1.0e-12
    assert_in_delta split.coverage, 0.999, 1.0e-12
    assert split.coverage < 1
  end
end
