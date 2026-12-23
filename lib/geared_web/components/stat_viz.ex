defmodule GearedWeb.StatViz do
  @moduledoc """
  Charts of estimates with their uncertainty, rendered as SVG on the
  server, like `GearedWeb.Viz`.

  - `impact/1`: one metric of a change by week, the teams with the change
    against the comparison teams, and the effect with its band. With own
    history, the mean before and the mean after the change take the place
    of the comparison line.
  - `scatter/1`: team weeks as dots, with an optional smoothed trend and
    its band.

  Each chart has a table view.
  """

  use Phoenix.Component

  attr :id, :string, required: true
  attr :metric, :map, required: true, doc: "a metric of `Geared.Annotations.Impact.estimate/4`"
  attr :format, :any, required: true, doc: "formats a value of the metric"
  attr :tick, :any, required: true, doc: "formats an axis tick, without the unit"
  attr :effect_format, :any, required: true, doc: "formats an effect, with its sign"

  def impact(assigns) do
    %{series: series} = assigns.metric
    {w, h, l, r, t, b} = {760, 170, 56, 12, 10, 30}
    first = series |> List.first() |> Map.fetch!(:week)
    last = series |> List.last() |> Map.fetch!(:week)
    # With own history, the mean before and the mean after the change are
    # flat lines over their weeks.
    own? = assigns.metric.method == :own_history

    means =
      if own?,
        do: [
          {"before", assigns.metric.mean_before, first, 0},
          {"after", assigns.metric.mean_after, 0, last + 1}
        ],
        else: []

    values = for s <- series, v <- [s.treated, s.expected], v != nil, do: v
    {lo, hi} = domain(values ++ Enum.map(means, &elem(&1, 1)))
    sx = fn k -> l + (k - first) / max(last + 1 - first, 1) * (w - l - r) end
    sy = fn v -> h - b - (v - lo) / (hi - lo) * (h - t - b) end

    levels =
      for {id, v, k1, k2} <- means,
          do: %{id: id, x1: sx.(k1), x2: sx.(k2), y: sy.(v), v: v, label: "Mean #{id} the change"}

    line = fn key ->
      for s <- series,
          v = Map.get(s, key),
          v != nil,
          do: %{x: sx.(s.week + 0.5), y: sy.(v), v: v, week: s.week}
    end

    assigns =
      assign(assigns,
        w: w,
        h: h,
        l: l,
        right: w - r,
        top: t,
        bottom: h - b,
        change_x: sx.(0),
        treated: line.(:treated),
        expected: line.(:expected),
        levels: levels,
        own?: own?,
        weeks: for(s <- series, do: %{x: sx.(s.week + 0.5), label: week_label(s.week)}),
        yticks: for(v <- ticks(lo, hi), do: {v, sy.(v)}),
        strip: strip(assigns.metric, l, w - r)
      )

    ~H"""
    <figure id={@id} class="max-w-4xl">
      <GearedWeb.Charts.switch id={@id} label={"#{@metric.label} by week"}>
        <:chart>
          <GearedWeb.Charts.axes x="Week relative to the change" y={@metric.label} />
          <GearedWeb.Charts.plot
            width={@w}
            height={@h}
            aria-label={"#{@metric.label} by week. The Table switch shows the values."}
          >
            <g :for={{v, y} <- @yticks}>
              <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
              <text
                x={@l - 6}
                y={y + 3}
                text-anchor="end"
                font-size="10"
                class="fill-muted-foreground"
              >
                {@tick.(v)}
              </text>
            </g>
            <text
              :for={wk <- @weeks}
              x={wk.x}
              y={@bottom + 14}
              text-anchor="middle"
              font-size="10"
              class="fill-muted-foreground"
            >
              {wk.label}
            </text>
            <text
              x={@right}
              y={@bottom + 27}
              text-anchor="end"
              font-size="10"
              class="fill-muted-foreground"
            >
              weeks from the change
            </text>
            <line
              x1={@change_x}
              x2={@change_x}
              y1={@top}
              y2={@bottom}
              class="stroke-foreground"
              stroke-width="1"
            />
            <text x={@change_x + 4} y={@top + 9} font-size="10" class="fill-foreground font-medium">
              Change
            </text>
            <line
              :for={m <- @levels}
              id={"#{@id}-#{m.id}"}
              x1={m.x1}
              x2={m.x2}
              y1={m.y}
              y2={m.y}
              stroke-width="2"
              stroke-dasharray="6 4"
              style="stroke: var(--muted-foreground)"
            >
              <title>{m.label}: {@format.(m.v)}</title>
            </line>
            <polyline
              :if={length(@expected) > 1}
              points={Enum.map_join(@expected, " ", &"#{&1.x},#{&1.y}")}
              fill="none"
              stroke-width="2"
              stroke-linejoin="round"
              stroke-linecap="round"
              style="stroke: var(--muted-foreground)"
            />
            <polyline
              :if={length(@treated) > 1}
              points={Enum.map_join(@treated, " ", &"#{&1.x},#{&1.y}")}
              fill="none"
              stroke-width="2"
              stroke-linejoin="round"
              stroke-linecap="round"
              style="stroke: var(--chart-1)"
            />
            <g :for={p <- @expected}>
              <circle
                cx={p.x}
                cy={p.y}
                r="4"
                class="stroke-card"
                stroke-width="2"
                style="fill: var(--muted-foreground)"
              />
              <circle cx={p.x} cy={p.y} r="12" fill="transparent" data-step>
                <title>
                  Comparison teams, moved to the same level before the change, week {week_label(
                    p.week
                  )}: {@format.(p.v)}
                </title>
              </circle>
            </g>
            <g :for={p <- @treated}>
              <circle
                cx={p.x}
                cy={p.y}
                r="4"
                class="stroke-card"
                stroke-width="2"
                style="fill: var(--chart-1)"
              />
              <circle cx={p.x} cy={p.y} r="12" fill="transparent" data-step>
                <title>Teams with the change, week {week_label(p.week)}: {@format.(p.v)}</title>
              </circle>
            </g>
          </GearedWeb.Charts.plot>
          <svg
            :if={@strip}
            viewBox={"0 0 #{@w} 34"}
            class="mt-2 h-auto w-full"
            role="img"
            aria-label={"Estimated effect #{@effect_format.(@metric.effect)}, 95% band #{@effect_format.(@metric.low)} to #{@effect_format.(@metric.high)}"}
          >
            <line
              x1={@strip.zero}
              x2={@strip.zero}
              y1="2"
              y2="22"
              class="stroke-foreground"
              stroke-width="1"
            />
            <line x1={@l} x2={@right} y1="12" y2="12" class="stroke-border" stroke-width="1" />
            <rect
              x={@strip.low}
              y="7"
              width={max(@strip.high - @strip.low, 2)}
              height="10"
              rx="5"
              style="fill: var(--chart-1); opacity: 0.25"
            />
            <circle
              cx={@strip.effect}
              cy="12"
              r="4"
              class="stroke-card"
              stroke-width="2"
              style="fill: var(--chart-1)"
            />
            <text
              x={@strip.zero}
              y="32"
              text-anchor="middle"
              font-size="10"
              class="fill-muted-foreground"
            >
              0
            </text>
            <text x={@l} y="32" font-size="10" class="fill-muted-foreground">
              {@effect_format.(-@strip.max)}
            </text>
            <text x={@right} y="32" text-anchor="end" font-size="10" class="fill-muted-foreground">
              {@effect_format.(@strip.max)}
            </text>
          </svg>
        </:chart>
        <:table>
          <thead>
            <tr>
              <GearedWeb.Charts.th csv="Week">Week</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="With the change" right>With the change</GearedWeb.Charts.th>
              <GearedWeb.Charts.th :if={@own?} csv="Mean of the period" right>
                Mean of the period
              </GearedWeb.Charts.th>
              <GearedWeb.Charts.th :if={!@own?} csv="Comparison" right>
                Comparison
              </GearedWeb.Charts.th>
              <GearedWeb.Charts.th :if={!@own?} csv="Comparison, moved" right>
                Comparison, moved
              </GearedWeb.Charts.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={s <- @metric.series}>
              <GearedWeb.Charts.td csv={s.week}>{week_label(s.week)}</GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={s.treated} right>
                {(s.treated && @format.(s.treated)) || "–"}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td
                :if={@own?}
                csv={if(s.week < 0, do: @metric.mean_before, else: @metric.mean_after)}
                right
              >
                {@format.(if(s.week < 0, do: @metric.mean_before, else: @metric.mean_after))}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td :if={!@own?} csv={s.control} right>
                {(s.control && @format.(s.control)) || "–"}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td :if={!@own?} csv={s.expected} right>
                {(s.expected && @format.(s.expected)) || "–"}
              </GearedWeb.Charts.td>
            </tr>
          </tbody>
        </:table>
      </GearedWeb.Charts.switch>
    </figure>
    """
  end

  # The weeks before the change are -1, -2 and so on, the weeks after it
  # +1, +2 and so on.
  defp week_label(k) when k < 0, do: "−#{-k}"
  defp week_label(k), do: "+#{k + 1}"

  # The effect and its band on an axis that is symmetric around zero.
  defp strip(%{status: :ok, effect: e, low: lo, high: hi}, left, right) do
    m = Enum.max([abs(lo), abs(hi), abs(e)]) * 1.2
    m = if m > 0, do: m, else: 1.0
    sx = fn v -> left + (v + m) / (2 * m) * (right - left) end
    %{zero: sx.(0), effect: sx.(e), low: sx.(lo), high: sx.(hi), max: m}
  end

  defp strip(_metric, _left, _right), do: nil

  attr :id, :string, required: true
  attr :points, :list, required: true, doc: "maps with x, y, color and title"
  attr :x_label, :string, required: true
  attr :y_label, :string, required: true
  attr :x_format, :any, required: true, doc: "formats an x tick"
  attr :y_format, :any, required: true, doc: "formats a y tick"
  attr :trend, :list, default: nil, doc: "maps with x, y, low and high"
  attr :label, :string, required: true, doc: "the name of the chart for screen readers"

  def scatter(assigns) do
    {w, h, l, r, t, b} = {760, 300, 64, 16, 12, 40}
    xs = Enum.map(assigns.points, & &1.x)
    ys = Enum.map(assigns.points, & &1.y)
    trend = assigns.trend || []
    {x0, x1} = domain(xs)
    {y0, y1} = domain(ys ++ Enum.flat_map(trend, &[&1.low, &1.high]))
    y0 = max(y0, 0)
    sx = fn v -> l + (v - x0) / (x1 - x0) * (w - l - r) end
    sy = fn v -> h - b - (min(max(v, y0), y1) - y0) / (y1 - y0) * (h - t - b) end

    band =
      case trend do
        [] ->
          nil

        _ ->
          upper = Enum.map(trend, &"#{sx.(&1.x)},#{sy.(&1.high)}")
          lower = trend |> Enum.reverse() |> Enum.map(&"#{sx.(&1.x)},#{sy.(&1.low)}")
          Enum.join(upper ++ lower, " ")
      end

    assigns =
      assign(assigns,
        w: w,
        h: h,
        l: l,
        right: w - r,
        top: t,
        bottom: h - b,
        dots: Enum.map(assigns.points, &Map.merge(&1, %{cx: sx.(&1.x), cy: sy.(&1.y)})),
        band: band,
        line: Enum.map_join(trend, " ", &"#{sx.(&1.x)},#{sy.(&1.y)}"),
        xticks: for(v <- ticks(x0, x1), do: {v, sx.(v)}),
        yticks: for(v <- ticks(y0, y1), do: {v, sy.(v)})
      )

    ~H"""
    <figure id={@id} class="max-w-4xl space-y-2" phx-hook="ChartTip" tabindex="0" aria-label={@label}>
      <GearedWeb.Charts.close_chart label={@label} />
      <div class="flex justify-end"><GearedWeb.Charts.expand id={@id} /></div>
      <GearedWeb.Charts.axes x={@x_label} y={@y_label} />
      <GearedWeb.Charts.plot
        width={@w}
        height={@h}
        aria-label={"#{@label}. The table view below has the values."}
      >
        <g :for={{v, y} <- @yticks}>
          <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
          <text x={@l - 8} y={y + 3} text-anchor="end" font-size="10" class="fill-muted-foreground">
            {@y_format.(v)}
          </text>
        </g>
        <text
          :for={{v, x} <- @xticks}
          x={x}
          y={@bottom + 15}
          text-anchor="middle"
          font-size="10"
          class="fill-muted-foreground"
        >
          {@x_format.(v)}
        </text>
        <text
          x={@right}
          y={@bottom + 32}
          text-anchor="end"
          font-size="10"
          class="fill-muted-foreground"
        >
          {@x_label}
        </text>
        <text
          transform={"rotate(-90 12 #{(@top + @bottom) / 2})"}
          x="12"
          y={(@top + @bottom) / 2}
          text-anchor="middle"
          font-size="10"
          class="fill-muted-foreground"
        >
          {@y_label}
        </text>
        <polygon :if={@band} points={@band} style="fill: var(--accent-ink); opacity: 0.1" />
        <polyline
          :if={@band}
          points={@line}
          fill="none"
          stroke-width="2"
          stroke-linejoin="round"
          stroke-linecap="round"
          style="stroke: var(--accent-ink)"
        />
        <g :for={d <- @dots}>
          <circle
            cx={d.cx}
            cy={d.cy}
            r="4.5"
            class="stroke-card"
            stroke-width="2"
            style={"fill: #{d.color}"}
          />
          <circle cx={d.cx} cy={d.cy} r="12" fill="transparent" data-step class="cursor-default">
            <title>{d.title}</title>
          </circle>
        </g>
      </GearedWeb.Charts.plot>
      <details id={"#{@id}-table"} class="text-xs">
        <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
          Table view
        </summary>
        <ul class="mt-2 space-y-0.5 tabular-nums">
          <li :for={d <- @dots} class="border-t border-border py-1">{d.title}</li>
        </ul>
      </details>
    </figure>
    """
  end

  # A domain with 8% padding. One value gets a domain around it.
  defp domain([]), do: {0.0, 1.0}

  defp domain(values) do
    {lo, hi} = Enum.min_max(values)
    pad = if hi > lo, do: (hi - lo) * 0.08, else: max(abs(hi) * 0.1, 0.5)
    {lo - pad, hi + pad}
  end

  # Round ticks inside [lo, hi], about 4 of them.
  defp ticks(lo, hi) do
    raw = (hi - lo) / 4
    magnitude = :math.pow(10, :math.floor(:math.log10(raw)))
    step = Enum.find([1, 2, 5, 10], &(&1 * magnitude >= raw)) * magnitude
    start = Float.ceil(lo / step) * step

    Stream.iterate(start, &(&1 + step))
    |> Enum.take_while(&(&1 <= hi + step * 1.0e-9))
    |> Enum.map(&(Float.round(&1 / step) * step))
  end
end
