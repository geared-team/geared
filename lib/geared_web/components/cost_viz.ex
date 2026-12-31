defmodule GearedWeb.CostViz do
  @moduledoc """
  Charts of agent token cost, rendered as SVG on the server, like
  `GearedWeb.Viz`. Each chart has `<title>` tooltips and a table view.

  - `burnup/1`: the token cost of the month against the budget, with a forecast
    (`Geared.Analytics.Burn`).
  """

  use GearedWeb, :html

  attr :value, :string, required: true

  def speed(assigns) do
    ~H"""
    <%= if mode = speed_badge(@value) do %>
      <span data-speed={@value} class={["rounded-md px-1.5 py-0.5 text-xs font-semibold", mode.class]}>
        {mode.label}
      </span>
    <% end %>
    """
  end

  defp speed_badge("normal"), do: %{label: "Standard", class: "text-muted-foreground"}
  defp speed_badge("fast"), do: %{label: "Fast", class: "bg-accent-ink/10 text-accent-ink"}

  defp speed_badge("ultrafast"),
    do: %{label: "Ultrafast", class: "bg-primary text-primary-foreground"}

  defp speed_badge(_), do: nil

  @outcomes [
    {"merged", "Merged", "var(--accent-ink)"},
    {"in_progress", "In progress", "#4478db"},
    {"closed", "Closed without merge", "var(--warning)"},
    {"no_commit_code", "Code without commit", "var(--mark-lime)"},
    {"no_commit_other", "Other work", "var(--muted-foreground)"}
  ]

  def outcome_label(key) do
    if key == "total", do: "Total", else: elem(List.keyfind(@outcomes, key, 0), 1)
  end

  attr :data, :map, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true

  def outcomes(assigns) do
    rows =
      for {key, label, color} <- [{"total", "Total", nil} | @outcomes] do
        values = Map.get(assigns.data, key, %{cost: 0, sessions: 0})
        %{key: key, label: label, color: color, cost: values.cost, sessions: values.sessions}
      end

    assigns =
      assign(assigns,
        rows: rows,
        total: assigns.data["total"].cost,
        merged: Enum.at(rows, 1).cost
      )

    ~H"""
    <.card id="spend-outcomes" title="Token cost by outcome">
      <div class="grid items-center gap-5 lg:grid-cols-[1fr_2fr] lg:gap-10">
        <div>
          <p class="text-lg font-semibold leading-snug">
            <span class="text-accent-ink">{share_label(@merged, @total)}</span>
            of recorded token cost went to merged PRs.
          </p>
          <div aria-hidden="true" class="mt-4 flex h-3 overflow-hidden rounded-full">
            <span
              :for={row <- @rows}
              :if={row.color && row.cost > 0}
              style={"flex: #{row.cost}; background: #{row.color}"}
            ></span>
          </div>
        </div>
        <table class="w-full text-right text-xs tabular-nums sm:text-sm">
          <thead class="text-muted-foreground">
            <tr>
              <th scope="col" class="pb-2 text-left">Outcome</th>
              <th scope="col" class="pb-2 pl-2">Sessions</th>
              <th scope="col" class="pb-2 pl-2">Token cost</th>
              <th scope="col" class="pb-2 pl-2">Share</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={row <- @rows}
              id={"outcome-#{row.key}"}
              class="border-t border-border first:font-semibold hover:bg-muted"
            >
              <th scope="row" class="py-2 text-left font-medium">
                <.link
                  :if={@access.visible == :all && row.sessions > 0}
                  navigate={GearedWeb.Filters.path(@range, @access, "/spend/outcomes", kind: row.key)}
                  class="flex items-center gap-2 underline decoration-input underline-offset-4 hover:text-accent-ink"
                >
                  <span
                    :if={row.color}
                    class="size-2.5 shrink-0 rounded-full"
                    style={"background: #{row.color}"}
                  ></span>{row.label}
                </.link>
                <span
                  :if={@access.visible != :all || row.sessions == 0}
                  class="flex items-center gap-2"
                >
                  <span
                    :if={row.color}
                    class="size-2.5 shrink-0 rounded-full"
                    style={"background: #{row.color}"}
                  ></span>{row.label}
                </span>
              </th>
              <td class="pl-2">{GearedWeb.Table.count(row.sessions)}</td>
              <td class="pl-2">{usd(row.cost)}</td>
              <td class="pl-2">{share_label(row.cost, @total)}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <.how id="outcomes-how" class="mt-3" summary="How are outcomes counted?">
        <p>
          Geared counts sessions with recorded token cost. It splits each session’s cost equally across its linked PRs. A session can appear in several rows but counts once in the total.
        </p>
        <p>
          In progress includes open or unsynced PRs and commits without a linked PR. Other work includes research, reading, operations and chat without a commit.
        </p>
      </.how>
    </.card>
    """
  end

  ## Coverage

  attr :id, :string, required: true
  attr :noun, :string, required: true, doc: "the rows, for example \"Teams\""
  attr :coverage, :any, required: true, doc: "the `coverage` of `Allocation.split/4`"

  @doc """
  The share of the token cost that the rows of an allocation table cover. The
  share rounds down, so 100% means all of the token cost, and only then the
  table has no Unassigned row.
  """
  def coverage(assigns) do
    ~H"""
    <p :if={@coverage} id={@id} class="mt-3 text-xs text-muted-foreground">
      {@noun} cover
      <span class="font-semibold tabular-nums">{trunc(Float.floor(@coverage * 100))}%</span>
      of the token cost.<span :if={@coverage < 1}> The Unassigned row has the rest.</span>
    </p>
    """
  end

  attr :id, :string, required: true
  attr :waste, :map, required: true, doc: "`Geared.Analytics.waste/1`"
  attr :href, :string, default: nil, doc: "the sessions of the waste"
  attr :class, :string, default: nil

  @doc """
  The spend that never reached main in one line, with the same words and
  numbers on each page that shows it.
  """
  def waste(assigns) do
    ~H"""
    <p id={@id} class={["text-sm", @class]}>
      <%= if @waste.share do %>
        Token cost that never reached main:
        <span class="font-semibold tabular-nums">{usd(@waste.waste)}</span>
        of {usd(@waste.total)}, {round(@waste.share * 100)}% of the token cost.
        <.link
          :if={@href}
          id={"#{@id}-link"}
          navigate={@href}
          class="font-medium text-accent-ink hover:underline"
        >
          See the sessions
        </.link>
      <% else %>
        No token cost in this period.
      <% end %>
    </p>
    """
  end

  attr :id, :string, required: true
  attr :priced, :map, required: true, doc: "`Geared.Analytics.priced/1`"
  attr :class, :string, default: nil

  @doc """
  The priced coverage of a token cost total: the share of the sessions with a
  cost and the part of the token cost that is an estimate. A session without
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
        <span :if={@priced.share} id={"#{@id}-share"}>
          {priced_share(@priced.share)} of the tokens have a cost
          ({grouped(@priced.priced_tokens)} of {grouped(@priced.tokens)}).
        </span>
        <span :if={!@priced.token_coverage_exact?} id={"#{@id}-unknown"}>
          Some older requests have expired. Token coverage is unknown.
        </span>
        <span :if={@priced.estimated > 0} id={"#{@id}-estimated"}>
          {usd(@priced.estimated)} ({priced_share(@priced.estimated / @priced.cost)}) estimated from token counts and list prices.
        </span>
      </p>
      <details
        :if={@priced.unpriced != []}
        id={"#{@id}-details"}
        class="mt-1"
      >
        <summary class="cursor-pointer hover:text-foreground">Sessions without a price</summary>
        <p class="mt-1">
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
  defp priced_share(share) when share > 0 and share < 0.005, do: "<1%"
  defp priced_share(share) when share < 1 and share >= 0.995, do: ">99%"
  defp priced_share(share), do: "#{round(share * 100)}%"

  ## Burn-up

  attr :id, :string, required: true
  attr :burn, :map, required: true, doc: "`Burn.burn/2`"

  def burnup(assigns) do
    {w, h, l, r, t, b} = {492, 232, 64, 122, 16, 32}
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
    <figure id={@id}>
      <GearedWeb.Charts.switch id={@id} label="Monthly token cost against the budget">
        <:chart>
          <GearedWeb.Charts.axes x="Day of month" y="Cumulative token cost (USD)" />

          <GearedWeb.Charts.plot
            width={@w}
            height={@h}
            aria-label="Monthly token cost against the budget. The Table switch shows the values."
          >
            <g :for={{v, y} <- @yticks}>
              <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
              <text
                x={@l - 8}
                y={y + 3}
                text-anchor="end"
                font-size="11"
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
              font-size="11"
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
              <text
                x={@right + 6}
                y={@budget_y + 4}
                font-size="11"
                class="fill-foreground font-medium"
              >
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
              data-step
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
          </GearedWeb.Charts.plot>
          <div class="mt-3 flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
            <span>
              <span class="mr-1 inline-block h-0.5 w-4 align-middle bg-chart-1" />Token cost this month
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
        </:chart>
        <:table>
          <thead>
            <tr>
              <GearedWeb.Charts.th csv="Day">Day</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="Token cost, USD" right>Token cost</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="This month, USD" right>This month</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="Note">Note</GearedWeb.Charts.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={d <- @burn.days}>
              <GearedWeb.Charts.td csv={d.day}>
                {Calendar.strftime(d.day, "%a %b %-d")}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={d.cost} places={2} right>{usd(d.cost)}</GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={d.total} places={2} right>{usd(d.total)}</GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={if d.spike, do: "Far above normal"}>
                {if d.spike, do: "Far above normal"}
              </GearedWeb.Charts.td>
            </tr>
            <tr :if={@f} class="text-muted-foreground">
              <GearedWeb.Charts.td csv={"Forecast, #{@burn.last_day}"}>
                Forecast, {Calendar.strftime(@burn.last_day, "%b %-d")}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={nil}></GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={@f.end} places={2} right>{usd(@f.end)}</GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={"#{usd(@f.low)} to #{usd(@f.high)}"}>
                {usd(@f.low)} to {usd(@f.high)}
              </GearedWeb.Charts.td>
            </tr>
          </tbody>
        </:table>
      </GearedWeb.Charts.switch>
    </figure>
    """
  end

  # The forecast label sits at the end of its line. When it would touch
  # the budget label, it moves to the far side of the budget label.
  defp label_y(y, budget_y) when is_number(budget_y) and abs(y - budget_y) < 16,
    do: if(y >= budget_y, do: budget_y + 20, else: budget_y - 12)

  defp label_y(y, _budget_y), do: y + 4

  ## Shared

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
