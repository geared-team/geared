defmodule GearedWeb.CostViz do
  @moduledoc """
  Charts of agent spend, rendered as SVG on the server, like
  `GearedWeb.Viz`. Each chart has `<title>` tooltips and a table view.

  - `waterfall/1`: all spend down to the spend still in the default branch
    (`Geared.Analytics.CostFlow.waterfall/2`).
  - `quadrant/1`: cost per delivery against escape rate for each unit
    (`Geared.Analytics.CostQuality`).
  - `burnup/1`: the spend of the month against the budget, with a forecast
    (`Geared.Analytics.Burn`).
  - `calendar/1`: agent and human time by weekday and hour
    (`Geared.Analytics.ActivityCalendar`).
  """

  use GearedWeb, :html

  alias Geared.Analytics.{ActivityCalendar, CostQuality}
  alias GearedWeb.Metrics

  ## Coverage

  attr :id, :string, required: true
  attr :noun, :string, required: true, doc: "the rows, for example \"Teams\""
  attr :coverage, :any, required: true, doc: "the `coverage` of `Allocation.split/4`"

  @doc "The share of the spend that the rows of an allocation table cover."
  def coverage(assigns) do
    ~H"""
    <p :if={@coverage} id={@id} class="mt-3 text-xs text-muted-foreground">
      {@noun} cover <span class="font-semibold tabular-nums">{round(@coverage * 100)}%</span>
      of the spend. The Unassigned row has the rest.
    </p>
    """
  end

  attr :id, :string, required: true
  attr :priced, :map, required: true, doc: "`Geared.Analytics.priced/1`"
  attr :class, :string, default: nil

  @doc """
  The priced coverage of a spend total: the share of the tokens with a cost
  at API list price, and the sessions without a cost by agent.
  """
  def priced(assigns) do
    ~H"""
    <p id={@id} class={["text-xs text-muted-foreground", @class]}>
      <span :if={@priced.share} id={"#{@id}-share"}>
        {priced_share(@priced.share)} of the tokens have a cost at API list price.
      </span>
      <span :for={u <- @priced.unpriced} id={"#{@id}-#{u.agent || "unknown"}"}>
        {agent_label(u.agent)}: {u.sessions} {if u.sessions == 1,
          do: "session",
          else: "sessions"} without a cost.
      </span>
    </p>
    """
  end

  # A share under 100% never rounds up to 100%.
  defp priced_share(share) when share < 1 and share >= 0.995, do: ">99%"
  defp priced_share(share), do: "#{round(share * 100)}%"

  ## Waterfall

  attr :id, :string, required: true
  attr :steps, :list, required: true, doc: "the steps of `CostFlow.waterfall/2`"

  def waterfall(assigns) do
    {w, label_w, value_w, row_h, bar_h} = {760, 190, 130, 30, 16}
    total = assigns.steps |> hd() |> Map.fetch!(:value)
    sx = fn v -> label_w + if(total > 0, do: v / total, else: 0) * (w - label_w - value_w) end

    bars =
      for {s, i} <- Enum.with_index(assigns.steps) do
        {lo, hi} = Enum.min_max([s.from, s.to])

        Map.merge(s, %{
          y: i * row_h,
          x: sx.(lo),
          w: if(s.value > 0, do: max(sx.(hi) - sx.(lo), 1.5), else: 0),
          end_x: sx.(hi),
          level: sx.(s.to),
          share: if(total > 0, do: s.value / total, else: 0)
        })
      end

    assigns =
      assign(assigns,
        w: w,
        h: length(bars) * row_h,
        label_w: label_w,
        row_h: row_h,
        bar_h: bar_h,
        bars: bars,
        links: Enum.zip(bars, tl(bars))
      )

    ~H"""
    <figure id={@id} class="space-y-3">
      <div class="overflow-x-auto">
        <svg
          viewBox={"0 0 #{@w} #{@h}"}
          class="h-auto w-full min-w-[600px]"
          role="img"
          aria-label="Spend waterfall. The table view below has the values."
        >
          <line
            :for={{a, b} <- @links}
            x1={a.level}
            x2={a.level}
            y1={a.y + (@row_h + @bar_h) / 2}
            y2={b.y + (@row_h - @bar_h) / 2}
            class="stroke-border"
            stroke-width="1"
          />
          <g :for={b <- @bars} id={"#{@id}-#{b.key}"} class="group">
            <title>{step_title(b)}</title>
            <rect x="0" y={b.y} width={@w} height={@row_h} fill="transparent" />
            <rect
              x={b.x}
              y={b.y + (@row_h - @bar_h) / 2}
              width={b.w}
              height={@bar_h}
              rx="3"
              class="transition-opacity group-hover:opacity-80"
              style={"fill: #{step_color(b.tone)}"}
            />
            <a :if={b.href} href={b.href}>
              <text
                x={@label_w - 10}
                y={b.y + @row_h / 2 + 4}
                text-anchor="end"
                font-size="12"
                class="fill-foreground underline"
              >
                {b.label}
              </text>
            </a>
            <text
              :if={!b.href}
              x={@label_w - 10}
              y={b.y + @row_h / 2 + 4}
              text-anchor="end"
              font-size="12"
              class={["fill-foreground", b.tone == :total && "font-semibold"]}
            >
              {b.label}
            </text>
            <text
              x={b.end_x + 6}
              y={b.y + @row_h / 2 + 4}
              font-size="11"
              class="fill-muted-foreground tabular-nums"
            >
              {if b.tone == :total, do: usd(b.value), else: "−#{usd(b.value)}"} · {round(
                b.share * 100
              )}%
            </text>
          </g>
        </svg>
      </div>
      <div class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
        <span>
          <span class="mr-1 inline-block size-2.5 rounded-sm align-middle bg-warning" />No lasting code
        </span>
        <span>
          <span class="mr-1 inline-block size-2.5 rounded-sm align-middle bg-muted-foreground" />Other spend
        </span>
        <span>
          <span class="mr-1 inline-block size-2.5 rounded-sm align-middle bg-chart-1" />Total
        </span>
      </div>
      <details id={"#{@id}-table"} class="text-xs">
        <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
          Table view
        </summary>
        <table class="mt-2 w-full">
          <thead>
            <tr class="text-left text-muted-foreground">
              <th class="py-1 pr-3 font-medium">Step</th>
              <th class="py-1 pr-3 text-right font-medium">Spend</th>
              <th class="py-1 text-right font-medium">Share</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={b <- @bars} class="border-t border-border">
              <td class="py-1 pr-3">
                <a :if={b.href} href={b.href} class="underline hover:text-accent-ink">{b.label}</a>
                <span :if={!b.href}>{b.label}</span>
                <span :if={b.tone == :waste} class="text-muted-foreground">(no lasting code)</span>
                <span :if={b.parts != []} class="text-muted-foreground">
                  ({Enum.map_join(b.parts, ", ", fn {l, v} -> "#{l}: #{usd(v)}" end)})
                </span>
              </td>
              <td class="py-1 pr-3 text-right tabular-nums">
                {if b.tone == :total, do: usd(b.value), else: "−#{usd(b.value)}"}
              </td>
              <td class="py-1 text-right tabular-nums">{round(b.share * 100)}%</td>
            </tr>
          </tbody>
        </table>
      </details>
    </figure>
    """
  end

  defp step_title(%{tone: :total} = b), do: "#{b.label}: #{usd(b.value)}"

  defp step_title(b) do
    parts = Enum.map_join(b.parts, "", fn {l, v} -> "\n#{l}: #{usd(v)}" end)
    waste = if b.tone == :waste, do: ", no lasting code", else: ""
    "#{b.label}: −#{usd(b.value)}, #{round(b.share * 100)}% of all spend#{waste}#{parts}"
  end

  defp step_color(:waste), do: "var(--warning)"
  defp step_color(:neutral), do: "var(--muted-foreground)"
  defp step_color(:total), do: "var(--chart-1)"

  ## Quadrant

  attr :id, :string, required: true
  attr :quadrant, :map, required: true, doc: "`CostQuality.quadrant/4`"
  attr :unit, :atom, required: true

  def quadrant(assigns) do
    {w, h, l, r, t, b} = {760, 380, 64, 24, 20, 44}
    q = assigns.quadrant
    dots = q.plotted
    xmax = max((dots |> Enum.map(& &1.cost_per_delivery) |> Enum.max(fn -> 0 end)) * 1.15, 1.0)
    ymax = min(max((dots |> Enum.map(& &1.escape) |> Enum.max(fn -> 0 end)) * 1.2, 0.05), 1.0)
    dmax = dots |> Enum.map(& &1.deliveries) |> Enum.max(fn -> 1 end)
    sx = fn x -> l + x / xmax * (w - l - r) end
    sy = fn y -> h - b - y / ymax * (h - t - b) end

    placed =
      dots
      |> Enum.map(fn u ->
        Map.merge(u, %{
          cx: sx.(u.cost_per_delivery),
          cy: sy.(u.escape),
          r: max(:math.sqrt(u.deliveries / dmax) * 22, 4)
        })
      end)

    assigns =
      assign(assigns,
        w: w,
        h: h,
        l: l,
        right: w - r,
        top: t,
        bottom: h - b,
        dots: Enum.sort_by(placed, &(-&1.r)),
        labels: dot_labels(placed, w - r),
        mx: q.median_cost && sx.(q.median_cost),
        my: q.median_escape && sy.(q.median_escape),
        xticks: Enum.map(ticks(xmax), &{&1, sx.(&1)}),
        yticks: Enum.map(ticks(ymax * 100), &{&1, sy.(&1 / 100)})
      )

    ~H"""
    <figure id={@id} class="space-y-3">
      <div :if={@dots != []} class="overflow-x-auto">
        <svg
          viewBox={"0 0 #{@w} #{@h}"}
          class="h-auto w-full min-w-[600px]"
          role="img"
          aria-label="Token cost per merged pull request against escape rate. The table view below has the values."
        >
          <g :for={{v, y} <- @yticks}>
            <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
            <text
              x={@l - 8}
              y={y + 3}
              text-anchor="end"
              font-size="10"
              class="fill-muted-foreground tabular-nums"
            >
              {v}%
            </text>
          </g>
          <text
            :for={{v, x} <- @xticks}
            x={x}
            y={@bottom + 16}
            text-anchor="middle"
            font-size="10"
            class="fill-muted-foreground tabular-nums"
          >
            ${v}
          </text>
          <text
            x={@right}
            y={@bottom + 34}
            text-anchor="end"
            font-size="10"
            class="fill-muted-foreground"
          >
            token cost per merged pull request (variant), USD
          </text>
          <text
            transform={"rotate(-90 14 #{(@top + @bottom) / 2})"}
            x="14"
            y={(@top + @bottom) / 2}
            text-anchor="middle"
            font-size="10"
            class="fill-muted-foreground"
          >
            escape rate
          </text>
          <line
            :if={@mx}
            x1={@mx}
            x2={@mx}
            y1={@top}
            y2={@bottom}
            class="stroke-muted-foreground"
            stroke-width="1"
            stroke-dasharray="4 4"
          />
          <line
            :if={@my}
            x1={@l}
            x2={@right}
            y1={@my}
            y2={@my}
            class="stroke-muted-foreground"
            stroke-width="1"
            stroke-dasharray="4 4"
          />
          <text
            :for={
              {label, x, y, anchor} <-
                if(@mx,
                  do: [
                    {"Cheap and safe", @l + 6, @bottom - 8, "start"},
                    {"Costly but safe", @right - 6, @bottom - 8, "end"},
                    {"Cheap but risky", @l + 6, @top + 12, "start"},
                    {"Costly and risky", @right - 6, @top + 12, "end"}
                  ],
                  else: []
                )
            }
            x={x}
            y={y}
            text-anchor={anchor}
            font-size="11"
            paint-order="stroke"
            stroke-width="4"
            stroke-linejoin="round"
            class="fill-muted-foreground stroke-card"
          >
            {label}
          </text>
          <g :for={d <- @dots} id={"#{@id}-dot-#{slug(d.name)}"} class="group">
            <title>{dot_title(d)}</title>
            <circle cx={d.cx} cy={d.cy} r={max(d.r, 12)} fill="transparent" />
            <circle
              cx={d.cx}
              cy={d.cy}
              r={d.r}
              class={[
                "transition-opacity group-hover:opacity-100",
                !d.low_confidence && "stroke-card"
              ]}
              stroke-width="2"
              style={
                if(d.low_confidence,
                  do: "fill: var(--card); stroke: var(--chart-1); opacity: 0.9",
                  else: "fill: var(--chart-1); opacity: 0.75"
                )
              }
            />
          </g>
          <text
            :for={lb <- @labels}
            x={lb.x}
            y={lb.y}
            text-anchor={lb.anchor}
            font-size="11"
            paint-order="stroke"
            stroke-width="3"
            stroke-linejoin="round"
            class="fill-foreground stroke-card font-medium"
          >
            {lb.text}
          </text>
        </svg>
      </div>
      <.empty :if={@dots == []}>
        No {unit_name(@unit)} has a delivery with a cost in this range yet.
      </.empty>
      <p :if={@quadrant.listed != []} id={"#{@id}-listed"} class="text-xs text-muted-foreground">
        Not plotted, no delivery or no cost: {Enum.map_join(
          @quadrant.listed,
          ", ",
          &"#{name(&1.name, @unit)} (#{&1.deliveries})"
        )}.
      </p>
      <details :if={@dots != []} id={"#{@id}-table"} class="text-xs">
        <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
          Table view
        </summary>
        <table class="mt-2 w-full">
          <thead>
            <tr class="text-left text-muted-foreground">
              <th class="py-1 pr-3 font-medium">{String.capitalize(unit_name(@unit))}</th>
              <th class="py-1 pr-3 text-right font-medium">Deliveries</th>
              <th class="py-1 pr-3 text-right font-medium">Escape rate</th>
              <th class="py-1 pr-3 text-right font-medium">
                Token cost per merged pull request (variant)
              </th>
              <th class="py-1 font-medium">Quadrant</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={d <- @quadrant.plotted} class="border-t border-border">
              <td class="py-1 pr-3">{name(d.name, @unit)}</td>
              <td class="py-1 pr-3 text-right tabular-nums">{d.deliveries}</td>
              <td class="py-1 pr-3 text-right tabular-nums">
                {pct(d.escape)} ({d.escaped})
              </td>
              <td class="py-1 pr-3 text-right tabular-nums">
                {Metrics.format(:cost_per_change, d.cost_per_delivery)}
              </td>
              <td class="py-1">
                <.low_confidence :if={d.low_confidence} n={d.deliveries} unit="deliveries" />
                <span :if={!d.low_confidence}>{CostQuality.quadrant_label(d.quadrant)}</span>
              </td>
            </tr>
            <tr :if={@quadrant.median_cost} class="border-t border-border text-muted-foreground">
              <td class="py-1 pr-3">Median</td>
              <td />
              <td class="py-1 pr-3 text-right tabular-nums">{pct(@quadrant.median_escape)}</td>
              <td class="py-1 pr-3 text-right tabular-nums">{usd(@quadrant.median_cost)}</td>
              <td />
            </tr>
          </tbody>
        </table>
      </details>
    </figure>
    """
  end

  defp dot_title(d) do
    quadrant =
      cond do
        d.low_confidence -> " Low confidence."
        d.quadrant -> " #{CostQuality.quadrant_label(d.quadrant)}."
        true -> ""
      end

    "#{name(d.name, nil)}: #{d.deliveries} deliveries, #{d.escaped} escaped (#{pct(d.escape)}), #{Metrics.format(:cost_per_change, d.cost_per_delivery)} per delivery.#{quadrant}"
  end

  # Each dot gets its name on its right, else on its left. A label that
  # would overlap a placed label is left out: the tooltip and the table
  # view have it.
  defp dot_labels(dots, right) do
    {labels, _} =
      dots
      |> Enum.sort_by(&{-&1.deliveries, &1.cy})
      |> Enum.flat_map_reduce([], fn d, boxes ->
        text = name(d.name, nil)
        tw = String.length(text) * 6.2

        candidates = [
          {d.cx + d.r + 4, d.cy + 4, "start", d.cx + d.r + 4},
          {d.cx - d.r - 4, d.cy + 4, "end", d.cx - d.r - 4 - tw}
        ]

        free =
          Enum.find(candidates, fn {_, y, _, x0} ->
            box = {x0, y - 10, x0 + tw, y + 3}
            x0 >= 0 and x0 + tw <= right and not Enum.any?(boxes, &overlap?(&1, box))
          end)

        case free do
          {x, y, anchor, x0} ->
            {[%{x: x, y: y, anchor: anchor, text: text}], [{x0, y - 10, x0 + tw, y + 3} | boxes]}

          nil ->
            {[], boxes}
        end
      end)

    labels
  end

  defp overlap?({a0, b0, a1, b1}, {c0, d0, c1, d1}),
    do: a0 < c1 and c0 < a1 and b0 < d1 and d0 < b1

  defp unit_name(:agent), do: "agent"
  defp unit_name(:model), do: "model"
  defp unit_name(:repository), do: "repository"

  defp name(nil, _unit), do: "unknown"
  defp name(key, _unit), do: agent_label(key)

  defp slug(nil), do: "unknown"
  defp slug(name), do: String.replace(name, ~r/[^A-Za-z0-9_-]/, "-")

  ## Burn-up

  attr :id, :string, required: true
  attr :burn, :map, required: true, doc: "`Burn.burn/2`"

  def burnup(assigns) do
    {w, h, l, r, t, b} = {760, 300, 64, 110, 16, 32}
    burn = assigns.burn
    f = burn.forecast
    days_in_month = burn.last_day.day
    ymax = Enum.max([burn.budget || 0, (f && f.high) || 0, burn.spent, 1.0]) * 1.1
    sx = fn day -> l + day / days_in_month * (w - l - r) end
    sy = fn v -> h - b - v / ymax * (h - t - b) end
    elapsed = burn.elapsed

    actual = [{0, 0.0} | Enum.map(burn.days, &{min(&1.day.day, elapsed), &1.total})]
    path = Enum.map_join(actual, " ", fn {d, v} -> "#{sx.(d)},#{sy.(v)}" end)
    {x_now, y_now} = {sx.(elapsed), sy.(burn.spent)}
    x_end = sx.(days_in_month)

    assigns =
      assign(assigns,
        w: w,
        h: h,
        l: l,
        right: w - r,
        top: t,
        bottom: h - b,
        path: path,
        area: "#{sx.(0)},#{sy.(0)} #{path} #{x_now},#{sy.(0)}",
        now: {x_now, y_now},
        forecast: f && {x_end, sy.(f.end)},
        band: f && "#{x_now},#{y_now} #{x_end},#{sy.(f.high)} #{x_end},#{sy.(f.low)}",
        budget_y: burn.budget && sy.(burn.budget),
        forecast_label_y: f && label_y(sy.(f.end), burn.budget && sy.(burn.budget)),
        spikes:
          for(
            d <- burn.days,
            d.spike,
            do: Map.merge(d, %{cx: sx.(min(d.day.day, elapsed)), cy: sy.(d.total)})
          ),
        hits:
          for(
            d <- burn.days,
            do: Map.merge(d, %{x: sx.(d.day.day - 1), w: sx.(1) - sx.(0)})
          ),
        xticks: for(d <- [1, 8, 15, 22, days_in_month], uniq: true, do: {d, sx.(d - 0.5)}),
        yticks: Enum.map(ticks(ymax), &{&1, sy.(&1)}),
        f: f
      )

    ~H"""
    <figure id={@id} class="space-y-3">
      <div class="overflow-x-auto">
        <svg
          viewBox={"0 0 #{@w} #{@h}"}
          class="h-auto w-full min-w-[600px]"
          role="img"
          aria-label="Spend of the month against the budget. The table view below has the values."
        >
          <g :for={{v, y} <- @yticks}>
            <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
            <text
              x={@l - 8}
              y={y + 3}
              text-anchor="end"
              font-size="10"
              class="fill-muted-foreground tabular-nums"
            >
              ${v}
            </text>
          </g>
          <text
            :for={{d, x} <- @xticks}
            x={x}
            y={@bottom + 16}
            text-anchor="middle"
            font-size="10"
            class="fill-muted-foreground tabular-nums"
          >
            {Calendar.strftime(Date.new!(@burn.today.year, @burn.today.month, d), "%b %-d")}
          </text>
          <polygon :if={@f} points={@band} style="fill: var(--chart-1); opacity: 0.12">
            <title>
              Forecast range for {Calendar.strftime(@burn.last_day, "%b %-d")}: {usd(@f.low)} to {usd(
                @f.high
              )}
            </title>
          </polygon>
          <polygon points={@area} style="fill: var(--chart-1); opacity: 0.1" />
          <line
            :if={@f}
            x1={elem(@now, 0)}
            y1={elem(@now, 1)}
            x2={elem(@forecast, 0)}
            y2={elem(@forecast, 1)}
            stroke-width="2"
            stroke-dasharray="5 4"
            stroke-linecap="round"
            style="stroke: var(--chart-1)"
          />
          <polyline
            points={@path}
            fill="none"
            stroke-width="2"
            stroke-linejoin="round"
            stroke-linecap="round"
            style="stroke: var(--chart-1)"
          />
          <g :if={@budget_y}>
            <line
              x1={@l}
              x2={@right}
              y1={@budget_y}
              y2={@budget_y}
              class="stroke-foreground"
              stroke-width="1"
            />
            <text x={@right + 6} y={@budget_y + 4} font-size="11" class="fill-foreground font-medium">
              Budget {usd_short(@burn.budget)}
            </text>
          </g>
          <text
            :if={@f}
            x={@right + 6}
            y={@forecast_label_y}
            font-size="11"
            class="fill-muted-foreground"
          >
            Forecast {usd_short(@f.end)}
          </text>
          <rect
            :for={d <- @hits}
            x={d.x}
            y={@top}
            width={d.w}
            height={@bottom - @top}
            fill="transparent"
            class="hover:fill-muted/40"
          >
            <title>
              {Calendar.strftime(d.day, "%b %-d")}: {usd(d.cost)}, {usd(d.total)} this month{if d.spike,
                do: ", #{Float.round(d.cost / d.spike, 1)} times the median day before it"}
            </title>
          </rect>
          <circle
            :for={s <- @spikes}
            id={"#{@id}-spike-#{s.day}"}
            cx={s.cx}
            cy={s.cy}
            r="5"
            class="stroke-card pointer-events-none"
            stroke-width="2"
            style="fill: var(--warning)"
          />
        </svg>
      </div>
      <div class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
        <span>
          <span class="mr-1 inline-block h-0.5 w-4 align-middle bg-chart-1" />Spend this month
        </span>
        <span :if={@f}>
          <span class="mr-1 inline-block w-4 border-t-2 border-dashed border-chart-1 align-middle" />Forecast
        </span>
        <span :if={@f}>
          <span class="mr-1 inline-block h-2.5 w-4 rounded-sm align-middle bg-chart-1/20" />Forecast range
        </span>
        <span :if={@burn.budget}>
          <span class="mr-1 inline-block h-px w-4 align-middle bg-foreground" />Budget
        </span>
        <span :if={@spikes != []}>
          <span class="mr-1 inline-block size-2.5 rounded-full align-middle bg-warning" />Far above the 14-day median
        </span>
      </div>
      <details id={"#{@id}-table"} class="text-xs">
        <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
          Table view
        </summary>
        <table class="mt-2 w-full">
          <thead>
            <tr class="text-left text-muted-foreground">
              <th class="py-1 pr-3 font-medium">Day</th>
              <th class="py-1 pr-3 text-right font-medium">Spend</th>
              <th class="py-1 pr-3 text-right font-medium">This month</th>
              <th class="py-1 font-medium">Note</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={d <- @burn.days} class="border-t border-border">
              <td class="py-1 pr-3">{Calendar.strftime(d.day, "%a %b %-d")}</td>
              <td class="py-1 pr-3 text-right tabular-nums">{usd(d.cost)}</td>
              <td class="py-1 pr-3 text-right tabular-nums">{usd(d.total)}</td>
              <td class="py-1">{if d.spike, do: "Far above normal"}</td>
            </tr>
            <tr :if={@f} class="border-t border-border text-muted-foreground">
              <td class="py-1 pr-3">Forecast,{Calendar.strftime(@burn.last_day, "%b %-d")}</td>
              <td />
              <td class="py-1 pr-3 text-right tabular-nums">{usd(@f.end)}</td>
              <td class="py-1">{usd(@f.low)} to {usd(@f.high)}</td>
            </tr>
          </tbody>
        </table>
      </details>
    </figure>
    """
  end

  # The forecast label sits at the end of its line. When it would touch
  # the budget label, it moves to the far side of the budget label.
  defp label_y(y, budget_y) when is_number(budget_y) and abs(y - budget_y) < 16,
    do: if(y >= budget_y, do: budget_y + 20, else: budget_y - 12)

  defp label_y(y, _budget_y), do: y + 4

  ## Calendar

  @days ~w(Mon Tue Wed Thu Fri Sat Sun)

  attr :id, :string, required: true
  attr :calendar, :map, required: true, doc: "`ActivityCalendar.calendar/1`"

  def calendar(assigns) do
    {cell_w, cell_h, left, top} = {29, 22, 44, 18}

    layers =
      for {key, label, color} <- [
            {:agent, "Agent time", "var(--author-agent)"},
            {:human, "Human steering", "var(--author-human)"}
          ] do
        cells = Map.fetch!(assigns.calendar, key)
        max = cells |> Map.values() |> Enum.max(fn -> 0 end)

        %{
          key: key,
          label: label,
          color: color,
          total: cells |> Map.values() |> Enum.sum(),
          legend: for(i <- 1..5, do: {step_opacity(i), max * i / 5}),
          cells:
            for(
              dow <- 1..7,
              hod <- 0..23,
              s = Map.get(cells, {dow, hod}, 0.0),
              do: %{
                dow: dow,
                hod: hod,
                seconds: s,
                x: left + hod * cell_w,
                y: top + (dow - 1) * cell_h,
                opacity: if(s > 0, do: step_opacity(bin(s, max)), else: 0)
              }
            )
        }
      end

    assigns =
      assign(assigns,
        layers: layers,
        w: left + 24 * cell_w,
        h: top + 7 * cell_h,
        cell_w: cell_w,
        cell_h: cell_h,
        left: left,
        top: top,
        days: @days,
        off: ActivityCalendar.off_hours_share(assigns.calendar.agent)
      )

    ~H"""
    <figure id={@id} class="space-y-3">
      <div class="flex flex-wrap items-center gap-2 text-xs">
        <.pill_group>
          <button
            :for={layer <- @layers}
            id={"#{@id}-by-#{layer.key}"}
            type="button"
            aria-pressed={to_string(layer.key == :agent)}
            class={"#{@id}-layer rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground aria-pressed:bg-primary aria-pressed:text-primary-foreground aria-pressed:shadow-primary"}
            phx-click={
              Enum.reduce(
                @layers,
                JS.set_attribute({"aria-pressed", "false"}, to: ".#{@id}-layer"),
                fn other, js ->
                  if other.key == layer.key,
                    do: JS.show(js, to: "##{@id}-#{other.key}"),
                    else: JS.hide(js, to: "##{@id}-#{other.key}")
                end
              )
              |> JS.set_attribute({"aria-pressed", "true"})
            }
          >
            {layer.label}
          </button>
        </.pill_group>
      </div>
      <div
        :for={layer <- @layers}
        id={"#{@id}-#{layer.key}"}
        class={["space-y-3", layer.key != :agent && "hidden"]}
      >
        <div class="overflow-x-auto">
          <svg
            viewBox={"0 0 #{@w} #{@h}"}
            class="h-auto w-full min-w-[600px]"
            role="img"
            aria-label={"#{layer.label} by weekday and hour. The table view below has the values."}
          >
            <text
              :for={hod <- 0..23//3}
              x={@left + hod * @cell_w + @cell_w / 2}
              y="11"
              text-anchor="middle"
              font-size="10"
              class="fill-muted-foreground tabular-nums"
            >
              {String.pad_leading("#{hod}", 2, "0")}
            </text>
            <text
              :for={{day, i} <- Enum.with_index(@days)}
              x="0"
              y={@top + i * @cell_h + @cell_h / 2 + 4}
              font-size="11"
              class="fill-muted-foreground"
            >
              {day}
            </text>
            <g :for={c <- layer.cells}>
              <title>
                {Enum.at(@days, c.dow - 1)} {String.pad_leading("#{c.hod}", 2, "0")}:00 to {String.pad_leading(
                  "#{c.hod + 1}",
                  2,
                  "0"
                )}:00: {hours(c.seconds)} {String.downcase(layer.label)}
              </title>
              <rect
                x={c.x + 1}
                y={c.y + 1}
                width={@cell_w - 2}
                height={@cell_h - 2}
                rx="3"
                class="fill-muted"
              />
              <rect
                :if={c.opacity > 0}
                x={c.x + 1}
                y={c.y + 1}
                width={@cell_w - 2}
                height={@cell_h - 2}
                rx="3"
                class="transition-opacity hover:opacity-70"
                style={"fill: #{layer.color}; opacity: #{c.opacity}"}
              />
            </g>
          </svg>
        </div>
        <div class="flex flex-wrap items-center gap-x-1.5 gap-y-1 text-xs text-muted-foreground">
          <span class="mr-1">{layer.label}, hours per cell:</span>
          <span>0</span>
          <span
            :for={{opacity, upper} <- layer.legend}
            class="inline-block h-2.5 w-5 rounded-sm"
            title={"up to #{hours(upper)}"}
            style={"background: #{layer.color}; opacity: #{opacity}"}
          />
          <span>{hours(layer.legend |> List.last() |> elem(1))}</span>
          <span class="ml-2">Total {hours(layer.total)}</span>
        </div>
        <details id={"#{@id}-#{layer.key}-table"} class="text-xs">
          <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
            Table view
          </summary>
          <div class="overflow-x-auto">
            <table class="mt-2 w-full">
              <thead>
                <tr class="text-left text-muted-foreground">
                  <th class="py-1 pr-3 font-medium">Hour</th>
                  <th :for={day <- @days} class="py-1 pr-3 text-right font-medium">{day}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={hod <- 0..23} class="border-t border-border">
                  <td class="py-1 pr-3 tabular-nums">{String.pad_leading("#{hod}", 2, "0")}:00</td>
                  <td
                    :for={dow <- 1..7}
                    class="py-1 pr-3 text-right tabular-nums"
                  >
                    {hours(Enum.find(layer.cells, &(&1.dow == dow and &1.hod == hod)).seconds)}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </details>
      </div>
      <p id={"#{@id}-off-hours"} class="text-xs text-muted-foreground">
        Overnight and weekend agent time: {pct(@off)} (Saturday, Sunday, and before 08:00 or from 20:00 on the other days).
      </p>
    </figure>
    """
  end

  # Five equal bins from zero to the largest cell.
  defp bin(s, max), do: min(ceil(s / max * 5), 5) |> max(1)
  defp step_opacity(i), do: Enum.at([0.18, 0.36, 0.55, 0.75, 1.0], i - 1)

  defp hours(seconds) when seconds < 36, do: if(seconds > 0, do: "<0.01 h", else: "0 h")
  defp hours(seconds), do: "#{Float.round(seconds / 3600, if(seconds < 360, do: 2, else: 1))} h"

  ## Shared

  defp pct(nil), do: "–"
  defp pct(share), do: "#{Float.round(share * 100, 1)}%"

  defp ticks(max) when max <= 0, do: [0]

  defp ticks(max) do
    raw = max / 4
    magnitude = :math.pow(10, :math.floor(:math.log10(raw)))
    step = Enum.find([1, 2, 5, 10], &(&1 * magnitude >= raw)) * magnitude
    for i <- 0..4, i * step <= max, do: trunc_if_whole(i * step)
  end

  defp trunc_if_whole(v) when v == trunc(v), do: trunc(v)
  defp trunc_if_whole(v), do: Float.round(v, 1)
end
