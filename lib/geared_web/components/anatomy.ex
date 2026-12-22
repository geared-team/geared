defmodule GearedWeb.Anatomy do
  @moduledoc """
  The session anatomy: one time axis for a session, with a lane for each
  kind of activity (`Geared.Analytics.SessionAnatomy`).

  The axis fits the whole session into the width of the chart. A bar is at
  least #{2}px wide, so a short call stays visible. Marks of one lane that
  would touch on the screen merge into one mark, and its tooltip gives the
  count. Each mark has a tooltip, and the table view has every mark with
  its times.
  """

  use Phoenix.Component

  alias Geared.Analytics.SessionAnatomy

  @width 760
  @label_w 168
  @lane_h 22
  @bar_h 10
  @axis_h 22
  @min_bar 2
  @table_rows 1000

  # The color of each lane, from the theme tokens, so both themes work.
  # The four bar lanes with a hue use the chart tokens, which pass the
  # dataviz palette validator on all pairs in both themes. Other is gray,
  # because its classes are neutral. Markers use the text ink, and their
  # lane label gives their identity.
  # Agent running and its upper bound share a hue: the upper bound is a
  # wash of it, a little stronger on the dark surface. Human time is the
  # union of the lanes below it, so it takes the text ink, not a hue.
  @colors %{
    "human" => {"var(--foreground)", 0.8},
    "steering" => {"var(--chart-1)", 1},
    "relaying" => {"var(--chart-2)", 1},
    "other" => {"var(--muted-foreground)", 1},
    "running" => {"var(--chart-4)", 1},
    "uncapped" => {"var(--chart-4)", 1},
    "approvals" => {"var(--foreground)", 1},
    "subagents" => {"var(--chart-3)", 1},
    "commits" => {"var(--foreground)", 1},
    "pull_requests" => {"var(--foreground)", 1}
  }

  @human ~w(human steering relaying other running uncapped)

  attr :id, :string, required: true
  attr :anatomy, :map, required: true, doc: "the result of `SessionAnatomy.build/1`"

  def anatomy(assigns) do
    %{start: start, finish: finish, lanes: lanes} = assigns.anatomy
    span = max(DateTime.diff(finish, start, :millisecond), 1000)
    plot = @width - @label_w - 8
    x = fn t -> @label_w + DateTime.diff(t, start, :millisecond) / span * plot end

    # The upper bound shares the row of Agent running, as a wash after the
    # counted part.
    {shown, rows_used} =
      lanes
      |> Enum.filter(&(&1.items != [] or &1.key in @human))
      |> Enum.map_reduce(0, fn lane, row ->
        {color, opacity} = Map.get(@colors, lane.key, {"var(--muted-foreground)", 0.75})
        row = if lane.key == "uncapped", do: row - 1, else: row

        {Map.merge(lane, %{
           y: @axis_h + row * @lane_h,
           color: color,
           opacity: opacity,
           marks: marks(lane, x),
           name: if(lane.key == "uncapped", do: nil, else: short(lane.label))
         }), row + 1}
      end)

    rows =
      for lane <- shown, item <- lane.items do
        %{lane: lane.label, item: item}
      end
      |> Enum.sort_by(& &1.item.s, DateTime)

    assigns =
      assign(assigns,
        width: @width,
        height: @axis_h + rows_used * @lane_h + 6,
        label_w: @label_w,
        axis_h: @axis_h,
        lane_h: @lane_h,
        bar_h: @bar_h,
        lanes: shown,
        ticks: ticks(span, x, start),
        start: start,
        rows: Enum.take(rows, @table_rows),
        more: max(length(rows) - @table_rows, 0)
      )

    ~H"""
    <figure id={@id} class="space-y-3">
      <GearedWeb.Charts.switch id={@id} label="The session on one time axis">
        <:chart>
          <GearedWeb.Charts.axes x="Time from session start" y="Activity type" />
          <svg
            viewBox={"0 0 #{@width} #{@height}"}
            class="h-auto w-full"
            role="img"
            aria-label="The session on one time axis, with a lane for each kind of activity. The Table switch shows every mark."
          >
            <g :for={{tx, label} <- @ticks}>
              <line x1={tx} x2={tx} y1={@axis_h - 4} y2={@height} style="stroke: var(--border)" />
              <text
                x={tx}
                y="12"
                text-anchor="middle"
                class="text-[10px]"
                style="fill: var(--muted-foreground)"
              >
                {label}
              </text>
            </g>
            <g :for={lane <- @lanes} id={"#{@id}-lane-#{lane.key}"}>
              <text
                :if={lane.name}
                x="0"
                y={lane.y + @lane_h / 2 + 4}
                class="text-[11px]"
                style="fill: var(--muted-foreground)"
              >
                <title>{lane.label}</title>
                {lane.name}
              </text>
              <line
                :if={lane.name}
                x1={@label_w}
                x2={@width - 8}
                y1={lane.y + @lane_h / 2}
                y2={lane.y + @lane_h / 2}
                style="stroke: var(--border)"
              />
              <g :for={m <- lane.marks} class="transition-opacity hover:opacity-70" data-step>
                <title>{m.title}</title>
                <rect
                  x={m.x - 3}
                  y={lane.y}
                  width={m.w + 6}
                  height={@lane_h}
                  fill="transparent"
                />
                <rect
                  :if={lane.kind == :bars}
                  x={m.x}
                  y={lane.y + (@lane_h - @bar_h) / 2}
                  width={m.w}
                  height={@bar_h}
                  rx="2"
                  class={lane.key == "uncapped" && "fill-chart-4/30 dark:fill-chart-4/60"}
                  style={
                    lane.key != "uncapped" && "fill: #{lane.color}; fill-opacity: #{lane.opacity}"
                  }
                />
                <circle
                  :if={lane.kind == :markers}
                  cx={m.x}
                  cy={lane.y + @lane_h / 2}
                  r="4"
                  style={"fill: #{lane.color}; stroke: var(--card); stroke-width: 2"}
                />
              </g>
            </g>
          </svg>
        </:chart>
        <:table>
          <thead>
            <tr>
              <GearedWeb.Charts.th csv="Lane">Lane</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="Start">Start</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="Duration, seconds" right>Duration</GearedWeb.Charts.th>
              <GearedWeb.Charts.th csv="Details">Details</GearedWeb.Charts.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={r <- @rows}>
              <GearedWeb.Charts.td csv={r.lane} class="text-muted-foreground">
                {r.lane}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={r.item.s}>+{offset(r.item.s, @start)}</GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={DateTime.diff(r.item.f, r.item.s, :millisecond) / 1000} right>
                {if r.item.f != r.item.s,
                  do: SessionAnatomy.duration(DateTime.diff(r.item.f, r.item.s, :millisecond))}
              </GearedWeb.Charts.td>
              <GearedWeb.Charts.td csv={r.item.title}>{r.item.title}</GearedWeb.Charts.td>
            </tr>
          </tbody>
        </:table>
      </GearedWeb.Charts.switch>
      <div class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
        <span>
          <span class="mr-1 inline-block h-2.5 w-4 rounded-sm align-middle bg-chart-4" />Agent running, counted
        </span>
        <span>
          <span class="mr-1 inline-block h-2.5 w-4 rounded-sm align-middle bg-chart-4/30 dark:bg-chart-4/60" />Upper bound, not counted
        </span>
      </div>
      <p class="text-xs text-muted-foreground">
        {Geared.Analytics.AttentionFlow.activity_label("steering")}, {Geared.Analytics.AttentionFlow.activity_label(
          "relaying"
        )} and Other are the waits before the next human action, by the type of the next prompt. Agent running counts until 15 minutes after the last human action in a turn. The faint bar after it is the upper bound: the agent still ran, but nobody acted. Human time is the union of these bars: where two bars overlap, the time counts once. Approvals are markers at the decision. Their tooltip has the wait for the decision when Geared has it.
      </p>
      <ul :if={@anatomy.later != []} id={"#{@id}-later"} class="text-xs text-muted-foreground">
        <li :for={l <- @anatomy.later}>
          After the session: {l.title}, {Calendar.strftime(l.at, "%Y-%m-%d %H:%M")} UTC
        </li>
      </ul>
      <p :if={@more > 0} class="text-xs text-muted-foreground">
        The table has the first marks. And {@more} more marks: the event table below has every row.
      </p>
    </figure>
    """
  end

  # The marks of a lane on the screen. Items that would touch merge into one
  # mark, whose tooltip gives the count and the time from the first start
  # to the last end.
  defp marks(lane, x) do
    lane.items
    |> Enum.sort_by(& &1.s, DateTime)
    |> Enum.map(fn i ->
      a = x.(i.s)
      %{x: a, e: max(x.(i.f), a + if(lane.kind == :bars, do: @min_bar, else: 0)), items: [i]}
    end)
    |> Enum.reduce([], fn
      m, [prev | rest] when m.x <= prev.e + 1 ->
        [%{prev | e: max(prev.e, m.e), items: [hd(m.items) | prev.items]} | rest]

      m, acc ->
        [m | acc]
    end)
    |> Enum.reverse()
    |> Enum.map(fn m ->
      items = Enum.reverse(m.items)

      %{
        x: m.x,
        w: m.e - m.x,
        title: title(lane, items)
      }
    end)
  end

  # A lane name that fits the label column. The tooltip has the full name.
  defp short(label) do
    if String.length(label) > 24, do: String.slice(label, 0, 23) <> "…", else: label
  end

  defp title(%{kind: :bars}, [one]),
    do: "#{one.title} (#{SessionAnatomy.duration(DateTime.diff(one.f, one.s, :millisecond))})"

  defp title(_lane, [one]), do: one.title

  defp title(lane, items) do
    first = hd(items).s
    last = items |> Enum.map(& &1.f) |> Enum.max(DateTime)

    "#{lane.label}: #{length(items)} marks over #{SessionAnatomy.duration(DateTime.diff(last, first, :millisecond))}. " <>
      (items |> Enum.take(3) |> Enum.map_join("; ", & &1.title)) <>
      if(length(items) > 3, do: "; …", else: "")
  end

  @steps [
    1,
    2,
    5,
    10,
    15,
    30,
    60,
    120,
    300,
    600,
    900,
    1800,
    3600,
    7200,
    10_800,
    21_600,
    43_200,
    86_400
  ]

  # Ticks at a round step, at most 6 of them.
  defp ticks(span_ms, x, start) do
    seconds = span_ms / 1000
    step = Enum.find(@steps, List.last(@steps), &(seconds / &1 <= 6))

    for k <- 0..trunc(seconds / step) do
      {x.(DateTime.add(start, k * step)), if(k == 0, do: "0", else: "+" <> clock(k * step))}
    end
  end

  defp clock(s) when s >= 3600 and rem(s, 3600) == 0, do: "#{div(s, 3600)} h"
  defp clock(s) when s >= 3600, do: "#{div(s, 3600)} h #{div(rem(s, 3600), 60)} min"
  defp clock(s) when s >= 60, do: "#{div(s, 60)} min"
  defp clock(s), do: "#{s} s"

  defp offset(t, start) do
    s = DateTime.diff(t, start)
    "#{div(s, 3600)}:#{pad(div(rem(s, 3600), 60))}:#{pad(rem(s, 60))}"
  end

  defp pad(n), do: String.pad_leading("#{n}", 2, "0")
end
