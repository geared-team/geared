defmodule GearedWeb.Viz do
  @moduledoc """
  Visualizations of the three leverage questions, rendered as SVG on the
  server, like `GearedWeb.Charts`.

  - `leverage_map/1`: each team at its human hours and deliveries, with rays
    for gear ratios (changes per hour) and a trail of the last weeks.
  - `spend_flow/1`: where the money went, from all spend to code that is
    still in the default branch.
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

    rays =
      for ratio <- [0.25, 0.5, 1, 2, 4] do
        {x, y} = if ratio * xmax <= ymax, do: {xmax, ratio * xmax}, else: {ymax / ratio, ymax}
        %{label: "#{ratio} / h", x2: sx.(x), y2: sy.(y)}
      end
      |> spread_ray_labels()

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
          class="fill-muted-foreground font-mono"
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
        class="fill-muted-foreground font-mono"
      >
        {v} h
      </text>
      <text
        x={@right}
        y={@bottom + 30}
        text-anchor="end"
        font-size="10"
        class="fill-muted-foreground font-mono"
      >
        human hours per week
      </text>
      <text
        transform={"rotate(-90 14 #{(@top + @bottom) / 2})"}
        x="14"
        y={(@top + @bottom) / 2}
        text-anchor="middle"
        font-size="10"
        class="fill-muted-foreground font-mono"
      >
        merged changes per week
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
          class="fill-muted-foreground font-mono"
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
  attr :flow, :map, required: true

  def spend_flow(assigns) do
    f = assigns.flow
    {w, h, gap} = {760, 300, 12}
    good = "var(--chart-2)"
    loss = "var(--muted-foreground)"

    columns = [
      [{:total, "All spend", f.total}],
      [
        {:with_commit, "Sessions with a commit", f.with_commit},
        {:without_commit, "No commit", f.without_commit}
      ],
      [
        {:in_pr, "In a pull request", f.in_pr},
        {:commit_no_pr, "No pull request", f.commit_no_pr}
      ],
      [
        {:merged, "Merged", f.merged},
        {:closed, "Closed", f.closed},
        {:open, "Open or not synced", f.open}
      ],
      if(f.surviving,
        do: [
          {:surviving, "Still in the code", f.surviving},
          {:churned, "Changed or removed", f.churned}
        ],
        else: []
      )
    ]

    links = [
      {:total, :with_commit, good},
      {:total, :without_commit, loss},
      {:with_commit, :in_pr, good},
      {:with_commit, :commit_no_pr, loss},
      {:in_pr, :merged, good},
      {:in_pr, :closed, loss},
      {:in_pr, :open, loss},
      {:merged, :surviving, good},
      {:merged, :churned, loss}
    ]

    scale = if f.total > 0, do: (h - 3 * gap) / f.total, else: 0
    col_x = fn i -> 8 + i * 150 end

    nodes =
      columns
      |> Enum.with_index()
      |> Enum.flat_map(fn {col, i} ->
        {nodes, _} =
          col
          |> Enum.filter(fn {_, _, v} -> v && v > 0 end)
          |> Enum.map_reduce(0.0, fn {key, label, v}, y ->
            height = max(v * scale, 1.5)

            {{key,
              %{
                label: label,
                value: v,
                x: col_x.(i),
                y: y,
                h: height,
                share: v / max(f.total, 0.01)
              }}, y + height + gap}
          end)

        nodes
      end)
      |> Map.new()

    # Each parent sends its links out from the top down, and each child
    # takes them in from the top down.
    {bands, _, _} =
      Enum.reduce(links, {[], %{}, %{}}, fn {from, to, color}, {acc, out, inn} ->
        with %{} = a <- nodes[from], %{} = c <- nodes[to] do
          thick = c.value * scale
          y0 = a.y + Map.get(out, from, 0.0)
          y1 = c.y + Map.get(inn, to, 0.0)
          x0 = a.x + 6
          x1 = c.x
          mid = (x0 + x1) / 2

          path =
            "M#{x0},#{y0} C#{mid},#{y0} #{mid},#{y1} #{x1},#{y1} L#{x1},#{y1 + thick} C#{mid},#{y1 + thick} #{mid},#{y0 + thick} #{x0},#{y0 + thick} Z"

          {[%{path: path, color: color, title: "#{a.label} → #{c.label}"} | acc],
           Map.update(out, from, thick, &(&1 + thick)), Map.update(inn, to, thick, &(&1 + thick))}
        else
          _ -> {acc, out, inn}
        end
      end)

    assigns = assign(assigns, w: w, h: h, nodes: Map.values(nodes), bands: Enum.reverse(bands))

    ~H"""
    <svg
      id={@id}
      viewBox={"0 0 #{@w} #{@h + 30}"}
      class="h-auto w-full"
      role="img"
      aria-label="Spend flow"
    >
      <path :for={band <- @bands} d={band.path} style={"fill: #{band.color}; opacity: 0.35"}>
        <title>{band.title}</title>
      </path>
      <g :for={node <- @nodes}>
        <rect x={node.x} y={node.y} width="6" height={node.h} rx="1" class="fill-foreground" />
        <text
          x={node.x + 12}
          y={node.y + min(node.h / 2, 14) + 4}
          font-size="11"
          class="fill-foreground font-medium"
        >
          {node.label}
        </text>
        <text
          x={node.x + 12}
          y={node.y + min(node.h / 2, 14) + 18}
          font-size="10"
          class="fill-muted-foreground font-mono"
        >
          ${round(node.value)} · {round(node.share * 100)}%
        </text>
      </g>
    </svg>
    """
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
              color: if(s.agent == "codex", do: "var(--chart-2)", else: "var(--chart-1)"),
              title:
                "#{if s.agent == "codex", do: "Codex", else: "Claude Code"}, #{Calendar.strftime(s.start, "%b %-d %H:%M")} to #{Calendar.strftime(s.finish, "%H:%M")} UTC",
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
        <text x={day.x + 3} y="12" font-size="10" class="fill-muted-foreground font-mono">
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

  defp ticks(max) do
    raw = max / 4
    magnitude = :math.pow(10, :math.floor(:math.log10(raw)))
    step = Enum.find([1, 2, 5, 10], &(&1 * magnitude >= raw)) * magnitude
    for i <- 0..4, i * step <= max, do: trunc_if_whole(i * step)
  end

  defp trunc_if_whole(v) when v == trunc(v), do: trunc(v)
  defp trunc_if_whole(v), do: Float.round(v, 1)
end
