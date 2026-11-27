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
  - `matrix/1`: correlations of practices and outcomes on a diverging
    scale, with a neutral midpoint.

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
    <figure id={@id} class="max-w-4xl space-y-2">
      <svg
        viewBox={"0 0 #{@w} #{@h}"}
        class="h-auto w-full"
        role="img"
        aria-label={"#{@metric.label} by week. The table view below has the values."}
      >
        <g :for={{v, y} <- @yticks}>
          <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
          <text x={@l - 6} y={y + 3} text-anchor="end" font-size="10" class="fill-muted-foreground">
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
          <circle cx={p.x} cy={p.y} r="12" fill="transparent">
            <title>
              Comparison teams, moved to the same level before the change, week {week_label(p.week)}: {@format.(
                p.v
              )}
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
          <circle cx={p.x} cy={p.y} r="12" fill="transparent">
            <title>Teams with the change, week {week_label(p.week)}: {@format.(p.v)}</title>
          </circle>
        </g>
      </svg>
      <svg
        :if={@strip}
        viewBox={"0 0 #{@w} 34"}
        class="h-auto w-full"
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
        <text x={@strip.zero} y="32" text-anchor="middle" font-size="10" class="fill-muted-foreground">
          0
        </text>
        <text x={@l} y="32" font-size="10" class="fill-muted-foreground">
          {@effect_format.(-@strip.max)}
        </text>
        <text x={@right} y="32" text-anchor="end" font-size="10" class="fill-muted-foreground">
          {@effect_format.(@strip.max)}
        </text>
      </svg>
      <details id={"#{@id}-table"} class="text-xs">
        <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
          Table view
        </summary>
        <table class="mt-2 w-full">
          <thead>
            <tr class="text-left text-muted-foreground">
              <th class="py-1 pr-3 font-medium">Week</th>
              <th class="py-1 pr-3 text-right font-medium">With the change</th>
              <th :if={@own?} class="py-1 text-right font-medium">Mean of the period</th>
              <th :if={!@own?} class="py-1 pr-3 text-right font-medium">Comparison</th>
              <th :if={!@own?} class="py-1 text-right font-medium">Comparison, moved</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={s <- @metric.series} class="border-t border-border tabular-nums">
              <td class="py-1 pr-3">{week_label(s.week)}</td>
              <td class="py-1 pr-3 text-right">{(s.treated && @format.(s.treated)) || "–"}</td>
              <td :if={@own?} class="py-1 text-right">
                {@format.(if(s.week < 0, do: @metric.mean_before, else: @metric.mean_after))}
              </td>
              <td :if={!@own?} class="py-1 pr-3 text-right">
                {(s.control && @format.(s.control)) || "–"}
              </td>
              <td :if={!@own?} class="py-1 text-right">
                {(s.expected && @format.(s.expected)) || "–"}
              </td>
            </tr>
          </tbody>
        </table>
      </details>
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
    <figure id={@id} class="max-w-4xl space-y-2">
      <svg
        viewBox={"0 0 #{@w} #{@h}"}
        class="h-auto w-full"
        role="img"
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
          <circle cx={d.cx} cy={d.cy} r="12" fill="transparent" class="cursor-default">
            <title>{d.title}</title>
          </circle>
        </g>
      </svg>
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

  attr :id, :string, required: true
  attr :rows, :list, required: true, doc: "{key, label} of the practices"
  attr :columns, :list, required: true, doc: "{key, label} of the outcomes"
  attr :cells, :map, required: true, doc: "{row, column} => cell of `Geared.Analytics.Drivers`"
  attr :selected, :any, default: nil
  attr :min, :integer, required: true

  def matrix(assigns) do
    ~H"""
    <div class="space-y-3">
      <div class="overflow-x-auto">
        <table id={@id} class="w-full border-separate border-spacing-0.5 text-sm">
          <thead>
            <tr>
              <th class="py-1 pr-3 text-left text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground">
                Practice
              </th>
              <th
                :for={{_, label} <- @columns}
                class="w-1/5 py-1 text-center text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground"
              >
                {label}
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={{row, label} <- @rows}>
              <th scope="row" class="py-1 pr-3 text-left font-normal">{label}</th>
              <td :for={{col, _} <- @columns} class="p-0">
                <button
                  type="button"
                  id={"cell-#{row}-#{col}"}
                  phx-click="cell"
                  phx-value-practice={row}
                  phx-value-outcome={col}
                  disabled={@cells[{row, col}].points == []}
                  title={cell_title(@cells[{row, col}], @min)}
                  class={[
                    "flex h-12 w-full flex-col items-center justify-center rounded-md transition enabled:hover:ring-2 enabled:hover:ring-ring disabled:cursor-default",
                    @selected == {row, col} && "ring-2 ring-foreground"
                  ]}
                  style={cell_style(@cells[{row, col}])}
                >
                  <span class="text-sm font-semibold tabular-nums">{cell_value(@cells[{row, col}])}</span>
                  <span class="text-[10px] tabular-nums opacity-80">{cell_note(@cells[{row, col}])}</span>
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <div class="flex flex-wrap items-center gap-3 text-xs text-muted-foreground">
        <span>Negative</span>
        <span class="flex overflow-hidden rounded-sm">
          <span
            :for={v <- ["neg-3", "neg-2", "neg-1", "mid", "pos-1", "pos-2", "pos-3"]}
            class="h-3 w-6"
            style={"background: var(--div-#{v})"}
          />
        </span>
        <span>Positive</span>
        <span class="ml-2">Blank: fewer than {@min} team weeks, no variation, or the 95% interval includes 0.</span>
      </div>
    </div>
    """
  end

  defp step(rho) do
    a = abs(rho)

    cond do
      a < 0.3 -> 1
      a < 0.5 -> 2
      true -> 3
    end
  end

  defp cell_style(%{status: :ok, rho: rho}) do
    side = if rho > 0, do: "pos", else: "neg"
    n = step(rho)
    "background: var(--div-#{side}-#{n}); color: var(--div-ink-#{n})"
  end

  defp cell_style(_cell), do: "background: var(--muted); color: var(--muted-foreground)"

  defp cell_value(%{status: :ok, rho: rho}), do: signed(rho)
  defp cell_value(%{status: :not_collected}), do: "Not collected"
  defp cell_value(_cell), do: "–"

  defp cell_note(%{status: :not_collected}), do: ""
  defp cell_note(%{status: :small, n: n}), do: "n = #{n}, too few"
  defp cell_note(%{status: :flat, n: n}), do: "n = #{n}, no variation"
  defp cell_note(%{status: :crosses_zero, n: n}), do: "n = #{n}, includes 0"
  defp cell_note(%{n: n}), do: "n = #{n}"

  defp cell_title(%{status: :not_collected}, _min),
    do: "Geared does not collect this value. The client sends only a hash of CLAUDE.md."

  defp cell_title(%{status: :small, n: n}, min), do: "#{n} team weeks. A cell needs #{min}."
  defp cell_title(%{status: :flat, n: n}, _min), do: "#{n} team weeks without variation."

  defp cell_title(%{status: :crosses_zero} = c, _min),
    do: "rho #{signed(c.rho)}, 95% interval #{signed(c.low)} to #{signed(c.high)}: includes 0."

  defp cell_title(%{status: :ok} = c, _min),
    do:
      "rho #{signed(c.rho)}, 95% interval #{signed(c.low)} to #{signed(c.high)}, #{c.n} team weeks."

  def signed(v) when v >= 0, do: "+" <> :erlang.float_to_binary(v * 1.0, decimals: 2)
  def signed(v), do: "−" <> :erlang.float_to_binary(abs(v) * 1.0, decimals: 2)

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
