defmodule Geared.Analytics.Sankey do
  @moduledoc """
  The data of a Sankey chart, built from paths (`GearedWeb.Viz.sankey/1`
  draws it).

  Each path is `{keys, value}` with one key for each column. A node is a
  key in a column, and its value is the sum of the paths through it. A link
  joins the nodes of two next columns. Every path goes through every
  column, so every column sums to the total, and the links into and out of
  a node sum to its value. A flow that ends early goes on through a
  "carry" node, for example "Not merged".

  `node` gives the look of each node: `node.(column, key)` returns a map
  with `label`, and optionally `tone` (`:waste`, `:carry` or the default
  `:neutral`), `href` and `rank` (lower first; nodes without a rank follow
  by value, largest first).
  """

  @doc "Builds a chart from `paths`, the column names and the node function."
  def build(paths, names, node) do
    paths = for {keys, v} <- paths, is_number(v) and v > 1.0e-9, do: {keys, v * 1.0}

    columns =
      for {name, i} <- Enum.with_index(names) do
        nodes =
          paths
          |> Enum.group_by(fn {keys, _} -> Enum.at(keys, i) end, &elem(&1, 1))
          |> Enum.map(fn {key, vs} ->
            meta = node.(i, key)

            %{
              id: "#{i}-#{key}",
              key: key,
              label: meta.label,
              tone: Map.get(meta, :tone, :neutral),
              href: Map.get(meta, :href),
              rank: Map.get(meta, :rank),
              value: Enum.sum(vs)
            }
          end)
          |> Enum.sort_by(&{is_nil(&1.rank), &1.rank, -&1.value})

        %{name: name, nodes: nodes}
      end

    links =
      paths
      |> Enum.flat_map(fn {keys, v} ->
        keys
        |> Enum.with_index()
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.map(fn [{a, i}, {b, j}] -> {{"#{i}-#{a}", "#{j}-#{b}"}, v} end)
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.map(fn {{from, to}, vs} -> %{from: from, to: to, value: Enum.sum(vs)} end)

    %{total: Enum.sum_by(paths, &elem(&1, 1)), columns: columns, links: links}
  end

end
