defmodule GearedWeb.Viz do
  @moduledoc """
  Charts rendered as SVG on the server, like `GearedWeb.Charts`.

  - `sankey/1`: flows in columns of nodes (`Geared.Analytics.Sankey`),
    with waste nodes in orange and a table view.
  - `rays/4` and `ticks/1`: the ratio rays and the axis ticks of the person
    map (`GearedWeb.PeopleViz.person_map/1`).
  """

  use Phoenix.Component

  attr :id, :string, required: true
  attr :chart, :map, required: true, doc: "a chart of `Geared.Analytics.Sankey.build/3`"
  attr :label, :string, required: true, doc: "the name of the chart for screen readers"
  attr :format, :any, required: true, doc: "a function that formats a value"
  attr :height, :integer, default: 280
  attr :waste, :string, default: "No lasting code", doc: "the name of the orange nodes"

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
    <figure id={@id} class="space-y-3">
      <svg
        viewBox={"0 0 #{@w} #{@h}"}
        class="h-auto w-full"
        role="img"
        aria-label={"#{@label}. The table view below has the values."}
      >
        <path
          :for={band <- @bands}
          d={band.path}
          style={"fill: #{band.color}; opacity: 0.3"}
          class="transition-opacity hover:opacity-60"
        >
          <title>{band.from} to {band.to}: {@format.(band.value)}</title>
        </path>
        <rect
          :for={n <- @nodes}
          x={n.x}
          y={n.y}
          width={@node_w}
          height={n.h}
          rx="2"
          style={"fill: #{node_color(n.tone)}"}
        >
          <title>{n.label}: {@format.(n.value)}, {round(n.share * 100)}%</title>
        </rect>
        <g :for={l <- @labels}>
          <path
            :if={abs(l.ly - l.anchor) > 3}
            d={"M#{l.x + @node_w + 1},#{l.anchor} L#{l.x + @node_w + 5},#{l.ly}"}
            class="stroke-border"
            fill="none"
          />
          <a :if={l.href} href={l.href} class="group">
            <.sankey_label l={l} node_w={@node_w} format={@format} waste={@waste} />
          </a>
          <.sankey_label :if={!l.href} l={l} node_w={@node_w} format={@format} waste={@waste} />
        </g>
      </svg>
      <div class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
        <span>
          <span class="mr-1 inline-block size-2.5 rounded-sm align-middle bg-warning" />{@waste}
        </span>
        <span>
          <span class="mr-1 inline-block size-2.5 rounded-sm align-middle bg-muted-foreground" />Other
        </span>
        <span :if={Enum.any?(@nodes, &(&1.tone == :carry))}>
          <span class="mr-1 inline-block size-2.5 rounded-sm align-middle bg-border" />Goes on, for the columns to add up
        </span>
      </div>
      <details id={"#{@id}-table"} class="text-xs">
        <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
          Table view
        </summary>
        <table class="mt-2 w-full">
          <thead>
            <tr class="text-left text-muted-foreground">
              <th class="py-1 pr-3 font-medium">Column</th>
              <th class="py-1 pr-3 font-medium">Node</th>
              <th class="py-1 pr-3 text-right font-medium">Value</th>
              <th class="py-1 text-right font-medium">Share</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={r <- @rows} class="border-t border-border">
              <td class="py-1 pr-3 text-muted-foreground">{r.column}</td>
              <td class="py-1 pr-3">
                <a :if={r.node.href} href={r.node.href} class="underline hover:text-accent-ink">
                  {r.node.label}
                </a>
                <span :if={!r.node.href}>{r.node.label}</span>
                <span :if={r.node.tone == :waste} class="text-muted-foreground">
                  ({String.downcase(@waste)})
                </span>
              </td>
              <td class="py-1 pr-3 text-right tabular-nums">{@format.(r.node.value)}</td>
              <td class="py-1 text-right tabular-nums">{round(r.node.share * 100)}%</td>
            </tr>
          </tbody>
        </table>
      </details>
    </figure>
    """
  end

  attr :l, :map, required: true
  attr :node_w, :integer, required: true
  attr :format, :any, required: true
  attr :waste, :string, required: true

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
      {@format.(@l.value)} · {round(@l.share * 100)}%{if @l.tone == :waste,
        do: " · #{String.downcase(@waste)}"}
    </text>
    """
  end

  defp node_color(:waste), do: "var(--warning)"
  defp node_color(:carry), do: "var(--border)"
  defp node_color(_), do: "var(--muted-foreground)"

  # A band is orange when it leads into or out of waste, else it has the
  # first chart color.
  defp band_color(a, c) do
    if :waste in [a.tone, c.tone], do: "var(--warning)", else: "var(--chart-1)"
  end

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
        color: band_color(a, c),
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

  @doc """
  The ratio rays of a plot of human hours (x, up to `xmax`) against
  deliveries (y, up to `ymax`): 0.25, 0.5, 1, 2 and 4 changes per hour, from
  the origin to the edge of the plot. `sx` and `sy` map a value to its
  position. Each ray has `label`, `x2`, `y2` and `show`.
  """
  def rays(xmax, ymax, sx, sy) do
    for ratio <- [0.25, 0.5, 1, 2, 4] do
      {x, y} = if ratio * xmax <= ymax, do: {xmax, ratio * xmax}, else: {ymax / ratio, ymax}
      %{label: "#{ratio} / h", x2: sx.(x), y2: sy.(y)}
    end
    |> spread_ray_labels()
  end

  # A ray label closer than 36 px to a shown one is hidden.
  defp spread_ray_labels(rays) do
    {rays, _} =
      Enum.map_reduce(rays, [], fn ray, shown ->
        free? = Enum.all?(shown, fn {x, y} -> abs(x - ray.x2) + abs(y - ray.y2) >= 36 end)

        if free?,
          do: {Map.put(ray, :show, true), [{ray.x2, ray.y2} | shown]},
          else: {Map.put(ray, :show, false), shown}
      end)

    rays
  end

  @doc "Axis ticks from 0 to `max`, at most 5, on round steps."
  def ticks(max) do
    raw = max / 4
    magnitude = :math.pow(10, :math.floor(:math.log10(raw)))
    step = Enum.find([1, 2, 5, 10], &(&1 * magnitude >= raw)) * magnitude
    for i <- 0..4, i * step <= max, do: trunc_if_whole(i * step)
  end

  defp trunc_if_whole(v) when v == trunc(v), do: trunc(v)
  defp trunc_if_whole(v), do: Float.round(v, 1)
end
