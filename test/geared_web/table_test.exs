defmodule GearedWeb.TableTest do
  use ExUnit.Case, async: true

  alias GearedWeb.Table

  defp columns,
    do: [
      %{key: "name", label: "Name", numeric: false, csv: & &1.name},
      %{key: "cost", label: "Cost (USD)", numeric: true, csv: & &1.cost},
      %{key: nil, label: "Note", numeric: false, csv: & &1.note}
    ]

  test "the URL gives the page and a whitelisted sort, else the defaults" do
    assert %Table{page: 1, sort: "name", dir: "asc"} =
             Table.params(%{}, columns(), {"name", "asc"})

    # A new sort key starts with numbers from the largest.
    assert %Table{page: 3, sort: "cost", dir: "desc"} =
             Table.params(%{"page" => "3", "sort" => "cost"}, columns(), {"name", "asc"})

    # A column without a key, a bad page and a bad direction fall back.
    assert %Table{page: 1, sort: "name", dir: "asc"} =
             Table.params(
               %{"page" => "-2", "sort" => "note", "dir" => "up"},
               columns(),
               {"name", "asc"}
             )
  end

  test "a page after the last one gives the first page" do
    rows = Enum.to_list(1..60)
    t = Table.params(%{"page" => "2"}, columns(), {"name", "asc"})
    assert {[51 | _] = page, %Table{page: 2, total: 60}} = Table.slice(rows, t)
    assert length(page) == 10

    t = Table.params(%{"page" => "9"}, columns(), {"name", "asc"})
    assert {[1 | _], %Table{page: 1, total: 60}} = Table.slice(rows, t)
  end

  test "a row without a value sorts last in both directions" do
    rows = [%{name: "b", cost: nil}, %{name: "a", cost: 2.0}, %{name: "c", cost: 5.0}]

    for {dir, order} <- [{"desc", ~w(c a b)}, {"asc", ~w(a c b)}] do
      t = Table.params(%{"sort" => "cost", "dir" => dir}, columns(), {"name", "asc"})
      assert rows |> Table.sort(t, columns()) |> Enum.map(& &1.name) == order
    end
  end

  defp csv(columns, rows),
    do: columns |> Table.csv(rows) |> Enum.to_list() |> IO.iodata_to_binary()

  test "the CSV quotes text and stops formulas" do
    rows = [
      %{name: "=HYPERLINK(\"x\")", cost: 1.5, note: nil},
      %{name: "a, b", cost: 2, note: "line\nbreak"}
    ]

    assert csv(columns(), rows) ==
             "Name,Cost (USD),Note\r\n" <>
               "\"'=HYPERLINK(\"\"x\"\")\",1.50,\r\n" <>
               "\"a, b\",2,\"line\nbreak\"\r\n"
  end

  test "the CSV rounds money to cents and other numbers to 4 decimals, never with an exponent" do
    columns = [
      %{key: nil, label: "Token cost (USD)", numeric: true, csv: & &1.cost},
      %{key: nil, label: "Share of token cost (%)", numeric: true, csv: & &1.share}
    ]

    rows = [
      %{cost: 5024.2173000000075, share: 3.637978807091713e-11},
      %{cost: 3.637978807091713e-11, share: 12.345678},
      %{cost: -1.0e-9, share: 1.0e21},
      %{cost: 1.0e-7 * 3, share: 0.5}
    ]

    assert csv(columns, rows) ==
             "Token cost (USD),Share of token cost (%)\r\n" <>
               "5024.22,0.0\r\n" <>
               "0.00,12.3457\r\n" <>
               "0.00,1000000000000000000000.0\r\n" <>
               "0.00,0.5\r\n"
  end
end
