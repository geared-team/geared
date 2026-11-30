defmodule GearedWeb.Viz do
  @moduledoc """
  Visualizations of the three leverage questions, rendered as SVG on the
  server, like `GearedWeb.Charts`.

  - `leverage_map/1`: each team at its human hours and deliveries, with rays
    for gear ratios (changes per hour) and a trail of the last weeks.
  - `sankey/1`: flows in columns of nodes (`Geared.Analytics.Sankey`),
    with waste nodes in orange and a table view.
  - `loom/1`: the sessions of each person on a time axis. Parallel sessions
    stack. Ticks are commits, diamonds are links to merged pull requests.
  """

  use Phoenix.Component

  # Teams are categories: the four categorical colors in a fixed order, then
  # gray, so a color never repeats for another team.
  @team_colors ["var(--chart-1)", "var(--chart-2)", "var(--chart-3)", "var(--chart-4)"]

  @doc "Team colors in name order. Teams after the fourth are gray."
  def team_colors(teams) do
    teams
    |> Enum.sort_by(&(&1 || "~"))
    |> Enum.with_index()
    |> Map.new(fn {team, i} -> {team, Enum.at(@team_colors, i, "var(--muted-foreground)")} end)
  end

  attr :id, :string, required: true
  attr :trails, :map, required: true, doc: "team => points, oldest first"

  def leverage_map(assigns) do
    {w, h, l, r, t, b} = {760, 360, 60, 110, 16, 36}
    points = assigns.trails |> Map.values() |> List.flatten()
    xmax = max(1.0, (points |> Enum.map(& &1.hours) |> Enum.max(fn -> 0 end)) * 1.15)
    ymax = max(1.0, (points |> Enum.map(& &1.deliveries) |> Enum.max(fn -> 0 end)) * 1.15)
    sx = fn x -> l + x / xmax * (w - l - r) end
    sy = fn y -> h - b - y / ymax * (h - t - b) end
    colors = team_colors(Map.keys(assigns.trails))

    rays = rays(xmax, ymax, sx, sy)

    trails =
      for {team, pts} <- assigns.trails do
        dots =
          pts
          |> Enum.with_index()
          |> Enum.map(fn {p, i} ->
            Map.merge(p, %{
              cx: sx.(p.hours),
              cy: sy.(p.deliveries),
              last: i == length(pts) - 1,
              opacity: 0.25 + 0.75 * (i + 1) / length(pts)
            })
          end)

        %{
          team: team || "no team",
          color: colors[team],
          dots: dots,
          path: Enum.map_join(dots, " ", &"#{&1.cx},#{&1.cy}")
        }
      end

    assigns =
      assign(assigns,
        w: w,
        h: h,
        l: l,
        origin: {sx.(0), sy.(0)},
        right: w - r,
        top: t,
        bottom: h - b,
        rays: rays,
        trails: trails,
        labels: trails |> Enum.map(&{&1, List.last(&1.dots)}) |> spread_team_labels(),
        xticks: Enum.map(ticks(xmax), &{&1, sx.(&1)}),
        yticks: Enum.map(ticks(ymax), &{&1, sy.(&1)})
      )

    ~H"""
    <svg
      id={@id}
      viewBox={"0 0 #{@w} #{@h}"}
      class="h-auto w-full"
      role="img"
      aria-label="Leverage map"
    >
      <g :for={{v, y} <- @yticks}>
        <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
        <text
          x={@l - 8}
          y={y + 3}
          text-anchor="end"
          font-size="10"
          class="fill-muted-foreground"
        >
          {v}
        </text>
      </g>
      <text
        :for={{v, x} <- @xticks}
        x={x}
        y={@bottom + 16}
        text-anchor="middle"
        font-size="10"
        class="fill-muted-foreground"
      >
        {v} h
      </text>
      <text
        x={@right}
        y={@bottom + 30}
        text-anchor="end"
        font-size="10"
        class="fill-muted-foreground"
      >
        human hours per week
      </text>
      <text
        transform={"rotate(-90 14 #{(@top + @bottom) / 2})"}
        x="14"
        y={(@top + @bottom) / 2}
        text-anchor="middle"
        font-size="10"
        class="fill-muted-foreground"
      >
        delivered changes per week
      </text>
      <g :for={ray <- @rays}>
        <line
          x1={elem(@origin, 0)}
          y1={elem(@origin, 1)}
          x2={ray.x2}
          y2={ray.y2}
          class="stroke-border"
          stroke-width="1"
          stroke-dasharray="3 4"
        />
        <text
          :if={ray.show}
          x={ray.x2 + 4}
          y={ray.y2 + 3}
          font-size="10"
          class="fill-muted-foreground"
        >
          {ray.label}
        </text>
      </g>
      <g :for={trail <- @trails}>
        <polyline
          points={trail.path}
          fill="none"
          stroke-width="2"
          style={"stroke: #{trail.color}; opacity: 0.5"}
        />
        <circle
          :for={dot <- trail.dots}
          cx={dot.cx}
          cy={dot.cy}
          r={if dot.last, do: 7, else: 4}
          class="stroke-card"
          stroke-width="2"
          style={"fill: #{trail.color}; opacity: #{dot.opacity}"}
        >
          <title>
            {trail.team}, week to {Calendar.strftime(dot.until, "%b %-d")}: {dot.deliveries} changes for {Float.round(
              dot.hours * 1.0,
              1
            )} h
          </title>
        </circle>
      </g>
      <text
        :for={label <- @labels}
        x={label.x}
        y={label.y}
        font-size="12"
        class="fill-foreground font-medium"
      >
        {label.team}
      </text>
    </svg>
    """
  end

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

  attr :id, :string, required: true
  attr :rows, :list, required: true, doc: "a list of {label, sessions}"
  attr :since, :any, required: true
  attr :until, :any, required: true
  attr :labels, :boolean, default: true

  def loom(assigns) do
    left = if assigns.labels, do: 150, else: 8
    {w, lane_h, pad} = {1000, 7, 8}
    span = max(DateTime.diff(assigns.until, assigns.since), 1)
    sx = fn t -> left + DateTime.diff(t, assigns.since) / span * (w - left - 8) end

    {rows, height} =
      Enum.map_reduce(assigns.rows, 24, fn {label, sessions}, y ->
        lanes = lanes(Enum.sort_by(sessions, & &1.start, DateTime))
        count = lanes |> Enum.map(& &1.lane) |> Enum.max(fn -> 0 end) |> Kernel.+(1)

        bars =
          for s <- lanes do
            x0 = sx.(clamp(s.start, assigns.since, assigns.until))
            x1 = sx.(clamp(s.finish, assigns.since, assigns.until))
            by = y + pad / 2 + s.lane * lane_h

            %{
              x: x0,
              y: by,
              w: max(x1 - x0, 2),
              color: GearedWeb.Format.agent_color(s.agent),
              title:
                "#{GearedWeb.Format.agent_label(s.agent)}, #{Calendar.strftime(s.start, "%b %-d %H:%M")} to #{Calendar.strftime(s.finish, "%H:%M")} UTC",
              commits: for({"commit", t} <- s.marks, do: sx.(t)),
              merges: for({"pull_request", t} <- s.marks, do: sx.(t))
            }
          end

        row_h = count * lane_h + pad
        {%{label: label, y: y, h: row_h, bars: bars}, y + row_h + 2}
      end)

    days =
      for d <- 0..div(span, 86_400) do
        t = DateTime.add(assigns.since, d * 86_400)
        %{x: sx.(t), label: Calendar.strftime(t, "%a %-d")}
      end
      |> Enum.filter(&(&1.x < w - 50))

    assigns = assign(assigns, w: w, h: height + 4, left: left, rows: rows, days: days)

    ~H"""
    <svg
      id={@id}
      viewBox={"0 0 #{@w} #{@h}"}
      class="h-auto w-full"
      role="img"
      aria-label="Session loom"
    >
      <g :for={day <- @days}>
        <line x1={day.x} x2={day.x} y1="16" y2={@h} class="stroke-border" stroke-width="1" />
        <text x={day.x + 3} y="12" font-size="10" class="fill-muted-foreground">
          {day.label}
        </text>
      </g>
      <g :for={row <- @rows}>
        <text :if={@labels} x="0" y={row.y + row.h / 2 + 4} font-size="11" class="fill-foreground">
          {row.label}
        </text>
        <g :for={bar <- row.bars}>
          <rect x={bar.x} y={bar.y} width={bar.w} height="5" rx="2.5" style={"fill: #{bar.color}"}>
            <title>{bar.title}</title>
          </rect>
          <line
            :for={x <- bar.commits}
            x1={x}
            x2={x}
            y1={bar.y - 1.5}
            y2={bar.y + 6.5}
            class="stroke-foreground"
            stroke-width="1.5"
          />
          <path
            :for={x <- bar.merges}
            d={"M#{x},#{bar.y - 3} l4,5.5 l-4,5.5 l-4,-5.5 Z"}
            class="fill-accent-ink stroke-card"
            stroke-width="1"
          />
        </g>
      </g>
    </svg>
    """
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

  # Team labels sit right of the last dot. A label that would overlap the
  # one above it moves down.
  defp spread_team_labels(pairs) do
    {labels, _} =
      pairs
      |> Enum.sort_by(fn {_trail, dot} -> dot.cy end)
      |> Enum.map_reduce(-100, fn {trail, dot}, last_y ->
        y = max(dot.cy + 4, last_y + 14)
        {%{team: trail.team, x: dot.cx + 11, y: y}, y}
      end)

    labels
  end

  # Puts each session in the first lane that is free at its start.
  defp lanes(sessions) do
    {placed, _} =
      Enum.map_reduce(sessions, [], fn s, ends ->
        case Enum.find_index(ends, &(DateTime.compare(&1, s.start) == :lt)) do
          nil -> {Map.put(s, :lane, length(ends)), ends ++ [s.finish]}
          i -> {Map.put(s, :lane, i), List.replace_at(ends, i, s.finish)}
        end
      end)

    placed
  end

  defp clamp(t, lo, hi) do
    cond do
      DateTime.compare(t, lo) == :lt -> lo
      DateTime.compare(t, hi) == :gt -> hi
      true -> t
    end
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
