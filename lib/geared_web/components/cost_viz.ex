defmodule GearedWeb.CostViz do
  @moduledoc """
  Charts of agent spend, rendered as SVG on the server, like
  `GearedWeb.Viz`. Each chart has `<title>` tooltips and a table view.

  - `burnup/1`: the spend of the month against the budget, with a forecast
    (`Geared.Analytics.Burn`).
  - `calendar/1`: agent and human time by weekday and hour
    (`Geared.Analytics.ActivityCalendar`).
  """

  use GearedWeb, :html

  alias Geared.Analytics.ActivityCalendar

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
  attr :waste, :map, required: true, doc: "`Geared.Analytics.waste/1`"
  attr :href, :string, default: nil, doc: "the sessions of the waste"
  attr :class, :string, default: nil

  @doc """
  The spend with no lasting code in one line, with the same words and
  numbers on each page that shows it.
  """
  def waste(assigns) do
    ~H"""
    <p id={@id} class={["text-sm", @class]}>
      <%= if @waste.share do %>
        Spend with no lasting code:
        <span class="font-semibold tabular-nums">{usd(@waste.waste)}</span>
        of {usd(@waste.total)}, {round(@waste.share * 100)}% of the spend.
        <.link
          :if={@href}
          id={"#{@id}-link"}
          navigate={@href}
          class="font-medium text-accent-ink hover:underline"
        >
          See the sessions
        </.link>
      <% else %>
        No spend in this period.
      <% end %>
    </p>
    """
  end

  attr :id, :string, required: true
  attr :priced, :map, required: true, doc: "`Geared.Analytics.priced/1`"
  attr :class, :string, default: nil

  @doc """
  The priced coverage of a spend total: the share of the sessions with a
  cost and the part of the spend that is an estimate. A session without
  tokens (Cursor without OpenTelemetry) has no cost, so the sessions share
  counts it. The share of the tokens with a cost, when it is below 100%,
  and the sessions without a cost by agent are behind a toggle.
  """
  def priced(assigns) do
    ~H"""
    <div id={@id} class={["text-xs text-muted-foreground", @class]}>
      <p>
        <span :if={@priced.session_share} id={"#{@id}-sessions"}>
          {sessions_priced(@priced)}
        </span>
        <span :if={@priced.estimated > 0} id={"#{@id}-estimated"}>
          {usd(@priced.estimated)} ({priced_share(@priced.estimated / @priced.cost)}) of the spend is an estimate from tokens and list prices.
        </span>
      </p>
      <details
        :if={(@priced.share && @priced.share < 1) || @priced.unpriced != []}
        id={"#{@id}-details"}
        class="mt-1"
      >
        <summary class="cursor-pointer hover:text-foreground">What has no cost</summary>
        <p class="mt-1">
          <span :if={@priced.share && @priced.share < 1} id={"#{@id}-share"}>
            {priced_share(@priced.share)} of the tokens have a cost.
          </span>
          <span :for={u <- @priced.unpriced} id={"#{@id}-#{u.agent || "unknown"}"}>
            {agent_label(u.agent)}: {u.sessions} {if u.sessions == 1,
              do: "session",
              else: "sessions"} without a cost.
          </span>
        </p>
      </details>
    </div>
    """
  end

  defp sessions_priced(%{session_share: 1.0, sessions: 1}), do: "The session has a cost."
  defp sessions_priced(%{session_share: 1.0, sessions: n}), do: "All #{n} sessions have a cost."

  defp sessions_priced(%{session_share: share, sessions: n}),
    do: "#{round(share * n)} of #{n} sessions (#{priced_share(share)}) have a cost."

  # A share under 100% never rounds up to 100%.
  defp priced_share(share) when share < 1 and share >= 0.995, do: ">99%"
  defp priced_share(share), do: "#{round(share * 100)}%"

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
      for {key, label, color, note} <- [
            {:agent, "Session time", "var(--author-agent)",
             "Each session counts from its first to its last event in each hour, also while it waits for a person. It is not the agent time below, which counts only the time while the agent works."},
            {:human, "Human reply time", "var(--author-human)",
             "The wait from the end of a turn to the next prompt, up to 15 minutes. Parallel sessions of one person count once."}
          ] do
        cells = Map.fetch!(assigns.calendar, key)
        max = cells |> Map.values() |> Enum.max(fn -> 0 end)

        %{
          key: key,
          label: label,
          color: color,
          note: note,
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
          <span id={"#{@id}-#{layer.key}-total"} class="ml-2">Total {hours(layer.total)}</span>
        </div>
        <p id={"#{@id}-#{layer.key}-note"} class="text-xs text-muted-foreground">{layer.note}</p>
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
        Overnight and weekend session time: {pct(@off)} (Saturday, Sunday, and before 08:00 or from 20:00 on the other days).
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
