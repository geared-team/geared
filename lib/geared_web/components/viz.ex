defmodule GearedWeb.Viz do
  @moduledoc """
  Charts rendered as SVG on the server, like `GearedWeb.Charts`.

  - `sankey/1`: flows in columns of nodes (`Geared.Analytics.Sankey`),
    with a table view.
  """

  use Phoenix.Component

  attr :id, :string, required: true
  attr :chart, :map, required: true, doc: "a chart of `Geared.Analytics.Sankey.build/3`"
  attr :label, :string, required: true, doc: "the name of the chart for screen readers"
  attr :format, :any, required: true, doc: "a function that formats a value"
  attr :height, :integer, default: 280

  def sankey(assigns) do
    %{columns: columns, links: links, total: total} = assigns.chart
    {w, h, node_w, gap, label_w} = {760, assigns.height, 8, 10, 150}
    count = length(columns)
    tallest = columns |> Enum.map(&length(&1.nodes)) |> Enum.max(fn -> 1 end)
    scale = if total > 0, do: (h - gap * max(tallest - 1, 0)) / total, else: 0
    step = (w - node_w - label_w) / max(count - 1, 1)

    nodes =
      for {col, i} <- Enum.with_index(columns),
          {n, y} <- stack(col.nodes, scale, gap),
          into: %{} do
        {n.id,
         Map.merge(n, %{
           x: i * step,
           y: y,
           h: max(n.value * scale, 2),
           share: if(total > 0, do: n.value / total, else: 0),
           column: col.name
         })}
      end

    bands = bands(links, nodes, scale, node_w)

    labels =
      nodes
      |> Map.values()
      |> Enum.group_by(& &1.x)
      |> Enum.flat_map(fn {_, ns} -> spread_labels(ns) end)

    bottom = labels |> Enum.map(&(&1.ly + 16)) |> Enum.max(fn -> h end) |> max(h)

    assigns =
      assign(assigns,
        w: w,
        h: bottom + 4,
        node_w: node_w,
        nodes: Map.values(nodes),
        bands: bands,
        labels: labels,
        rows:
          for(
            col <- columns,
            n <- col.nodes,
            do: %{column: col.name, node: nodes[n.id]}
          )
      )

    ~H"""
    <figure id={@id}>
      <GearedWeb.Charts.switch id={@id} label={@label}>
        <:chart>
          <p class="mb-2 text-xs font-medium">
            {Enum.map_join(@chart.columns, " → ", & &1.name)}
            <span class="ml-2 text-muted-foreground">Band width shows the amount.</span>
          </p>
          <GearedWeb.Charts.plot
            width={@w}
            height={@h}
            aria-label={"#{@label}. The Table switch shows the values."}
          >
            <path
              :for={band <- @bands}
              d={band.path}
              style="fill: var(--chart-1); opacity: 0.3"
              class="transition-opacity hover:opacity-60"
            >
              <title>{band.from} → {band.to}&#10;Amount: {@format.(band.value)}</title>
            </path>
            <rect
              :for={n <- @nodes}
              x={n.x}
              y={n.y}
              width={@node_w}
              height={n.h}
              rx="2"
              style={"fill: #{node_color(n.tone)}"}
              data-step
            >
              <title>
                {n.label}&#10;Amount: {@format.(n.value)}&#10;Share: {round(n.share * 100)}%
              </title>
            </rect>
            <g :for={l <- @labels}>
              <path
                :if={abs(l.ly - l.anchor) > 3}
                d={"M#{l.x + @node_w + 1},#{l.anchor} L#{l.x + @node_w + 5},#{l.ly}"}
                class="stroke-border"
                fill="none"
              />
              <a :if={l.href} href={l.href} class="group">
                <.sankey_label l={l} node_w={@node_w} format={@format} />
              </a>
              <.sankey_label :if={!l.href} l={l} node_w={@node_w} format={@format} />
            </g>
          </GearedWeb.Charts.plot>
          <div class="mt-3 flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
            <span>
              <span class="mr-1 inline-block size-2.5 rounded-sm align-middle bg-muted-foreground" />Other
            </span>
            <span :if={Enum.any?(@nodes, &(&1.tone == :carry))}>
              <span class="mr-1 inline-block size-2.5 rounded-sm align-middle bg-border" />Goes on, for the columns to add up
            </span>
          </div>
        </:chart>
        <:table>
          <thead>
            <tr>
              <GearedWeb.Charts.th csv="Column">Column</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="Node">Node</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="Value" right>Value</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="Share" right>Share</GearedWeb.Charts.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={r <- @rows}>
              <GearedWeb.Charts.td csv={r.column} class="text-muted-foreground">
                {r.column}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={r.node.label}>
                <a :if={r.node.href} href={r.node.href} class="underline hover:text-accent-ink">
                  {r.node.label}
                </a>
                <span :if={!r.node.href}>{r.node.label}</span>
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={r.node.value * 1.0} right>
                {@format.(r.node.value)}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={r.node.share * 1.0} right>
                {round(r.node.share * 100)}%
              </GearedWeb.Charts.td>
            </tr>
          </tbody>
        </:table>
      </GearedWeb.Charts.switch>
    </figure>
    """
  end

  attr :l, :map, required: true
  attr :node_w, :integer, required: true
  attr :format, :any, required: true

  defp sankey_label(assigns) do
    ~H"""
    <text
      x={@l.x + @node_w + 6}
      y={@l.ly - 2}
      font-size="11"
      paint-order="stroke"
      stroke-width="3"
      stroke-linejoin="round"
      class={["fill-foreground stroke-card font-medium", @l.href && "underline"]}
    >
      {@l.label}
    </text>
    <text
      x={@l.x + @node_w + 6}
      y={@l.ly + 11}
      font-size="10"
      paint-order="stroke"
      stroke-width="3"
      stroke-linejoin="round"
      class="fill-muted-foreground stroke-card"
    >
      {@format.(@l.value)} ({round(@l.share * 100)}%)
    </text>
    """
  end

  defp node_color(:carry), do: "var(--border)"
  defp node_color(_), do: "var(--muted-foreground)"

  defp stack(nodes, scale, gap) do
    {placed, _} =
      Enum.map_reduce(nodes, 0.0, fn n, y -> {{n, y}, y + max(n.value * scale, 2) + gap} end)

    placed
  end

  # Each node sends its bands out from the top down in the order of their
  # targets, and takes them in from the top down in the order of their
  # sources, so bands cross as little as possible.
  defp bands(links, nodes, scale, node_w) do
    links = for l <- links, nodes[l.from] && nodes[l.to], do: l

    out =
      links
      |> Enum.group_by(& &1.from)
      |> Enum.flat_map(fn {from, ls} ->
        ls |> Enum.sort_by(&nodes[&1.to].y) |> offsets(nodes[from].y, scale)
      end)
      |> Map.new()

    inn =
      links
      |> Enum.group_by(& &1.to)
      |> Enum.flat_map(fn {to, ls} ->
        ls |> Enum.sort_by(&nodes[&1.from].y) |> offsets(nodes[to].y, scale)
      end)
      |> Map.new()

    for l <- links do
      {a, c} = {nodes[l.from], nodes[l.to]}
      thick = l.value * scale
      {y0, y1} = {out[l], inn[l]}
      {x0, x1} = {a.x + node_w, c.x}
      mid = (x0 + x1) / 2

      %{
        path:
          "M#{x0},#{y0} C#{mid},#{y0} #{mid},#{y1} #{x1},#{y1} L#{x1},#{y1 + thick} C#{mid},#{y1 + thick} #{mid},#{y0 + thick} #{x0},#{y0 + thick} Z",
        from: a.label,
        to: c.label,
        value: l.value
      }
    end
  end

  defp offsets(links, top, scale) do
    {pairs, _} = Enum.map_reduce(links, top, fn l, y -> {{l, y}, y + l.value * scale} end)
    pairs
  end

  # Each label sits at the middle of its node. A label that would overlap
  # the one above it moves down, and a line joins it to its node.
  defp spread_labels(nodes) do
    {labels, _} =
      nodes
      |> Enum.sort_by(& &1.y)
      |> Enum.map_reduce(-100, fn n, last ->
        anchor = n.y + n.h / 2
        ly = Enum.max([anchor, last + 28, 12])
        {Map.merge(n, %{anchor: anchor, ly: ly}), ly}
      end)

    labels
  end
end
