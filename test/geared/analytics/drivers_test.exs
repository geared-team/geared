defmodule Geared.Analytics.DriversTest do
  use ExUnit.Case, async: true

  alias Geared.Analytics.Drivers

  # Team weeks where Leverage rises with the parallel sessions, Cost has
  # no relation to them, and the auto-approve share never changes.
  defp rows(n) do
    for i <- 1..n do
      %{
        team: "t#{rem(i, 5)}",
        week: -div(i, 5),
        parallel: 1 + i / 10,
        leverage: 0.1 + i / 100 + rem(i * 7, 5) / 100,
        cost: 40.0 + rem(i * 37, 11),
        slip: nil,
        auto_approve: 0.2,
        plan_share: nil,
        relay_share: nil,
        prompt_length: nil,
        mcp_servers: if(rem(i, 2) == 0, do: 1.0)
      }
    end
  end

  test "a cell shows a correlation only with enough team weeks and an interval away from zero" do
    cells = Drivers.matrix(rows(40))

    assert %{status: :ok, n: 40, rho: rho, low: low} = cells[{:parallel, :leverage}]
    assert rho > 0.9 and low > 0

    assert %{status: :crosses_zero, low: low, high: high} = cells[{:parallel, :cost}]
    assert low < 0 and high > 0

    assert %{status: :flat, n: 40} = cells[{:auto_approve, :leverage}]
    assert %{status: :small, n: 0} = cells[{:parallel, :slip}]
    # Only every second week has an MCP value: 20 team weeks are too few.
    assert %{status: :small, n: 20} = cells[{:mcp_servers, :leverage}]
    assert %{status: :not_collected, points: []} = cells[{:claude_md, :cost}]
  end

  test "29 team weeks are too few, 30 are enough" do
    assert %{status: :small, n: 29} = Drivers.matrix(rows(29))[{:parallel, :leverage}]
    assert %{status: :ok, n: 30} = Drivers.matrix(rows(30))[{:parallel, :leverage}]
  end

  test "the trend needs 20 team weeks with spread in the practice" do
    pairs = for i <- 1..19, do: {i * 1.0, i * 0.1}
    assert Drivers.trend(pairs) == nil
    assert [%{x: 1.0} | _] = band = Drivers.trend([{20.0, 2.0} | pairs])
    assert length(band) == 24
    assert Drivers.trend(for i <- 1..25, do: {1.0, i * 1.0}) == nil
  end
end
