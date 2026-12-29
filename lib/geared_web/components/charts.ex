defmodule GearedWeb.Charts do
  @moduledoc """
  Server-rendered SVG charts. They update with every LiveView render.

  Each chart sits in `switch/1`, which shows it or its table. The `ChartTip`
  hook of the switch turns the `<title>` of each mark into a tooltip that
  follows the pointer, a tap and the arrow keys. Without JavaScript, the
  `<title>` shows as the native tooltip of the browser.
  """

  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @height 170
  @left 40
  @right 8
  @top 8
  @bottom 24
  @gap 2

  attr :x, :string, required: true
  attr :y, :string, required: true

  def axes(assigns) do
    ~H"""
    <div class="chart-axes">
      <span><b>X</b>{@x}</span>
      <span><b>Y</b>{@y}</span>
    </div>
    """
  end

  @doc """
  A stacked column chart with one column for each bucket.

  `series` is a list of `{key, label, css_color}`. `values` maps
  `{bucket, key}` to a number. `format` formats axis and tooltip values.
  `markers` is a list of `{bucket, title}`: each one draws a vertical line
  at the start of its bucket and adds its title to the tooltip.
  """
  attr :id, :string, required: true
  attr :buckets, :list, required: true
  attr :series, :list, required: true
  attr :values, :map, required: true
  attr :format, :any, required: true
  attr :bucket_label, :any, required: true
  attr :integer, :boolean, default: false, doc: "counts: axis steps of at least 1"
  attr :markers, :list, default: []
  attr :x_axis, :string, default: "Time"
  attr :y_axis, :string, default: "Count"
  attr :money, :boolean, default: false, doc: "the CSV rounds the values to cents"
  attr :table_format, :any, default: nil, doc: "formats the table values; `format` when nil"

  attr :average, :map,
    default: nil,
    doc: "`%{value, label}`: a dashed line at `value` with the text `label`"

  attr :width, :integer,
    default: 360,
    doc: "the drawing width; a wider card needs more, so text keeps its size"

  def stacked_columns(assigns) do
    totals = Enum.map(assigns.buckets, fn b -> total(assigns.values, b, assigns.series) end)
    {max, ticks} = scale(Enum.max([0 | Enum.reject(totals, &is_nil/1)]), assigns.integer)
    width = assigns.width
    plot_w = width - @left - @right
    plot_h = @height - @top - @bottom
    n = max(length(assigns.buckets), 1)
    slot = plot_w / n
    bar = min(24, slot * 0.7)
    label_every = max(1, ceil(n / 5))

    columns =
      assigns.buckets
      |> Enum.with_index()
      |> Enum.map(fn {bucket, i} ->
        x = @left + i * slot + (slot - bar) / 2
        segments = segments(bucket, assigns.series, assigns.values, max, plot_h)
        marks = for {^bucket, title} <- assigns.markers, do: title

        %{
          bucket: bucket,
          i: i,
          x: x,
          slot_x: @left + i * slot,
          segments: segments,
          marks: marks,
          total: Enum.at(totals, i)
        }
      end)

    assigns =
      assign(assigns,
        width: width,
        height: @height,
        columns: columns,
        bar: bar,
        slot: slot,
        label_every: label_every,
        ticks: Enum.map(ticks, &{&1, y(&1, max, plot_h)}),
        plot_left: @left,
        top: @top,
        plot_right: width - @right,
        baseline: @top + plot_h,
        average_y: assigns.average && Kernel.max(y(assigns.average.value, max, plot_h), @top),
        places: if(assigns.money, do: 2, else: 4)
      )

    ~H"""
    <div id={@id}>
      <.switch id={@id} label={"#{@y_axis} by #{@x_axis}"}>
        <:chart>
          <.axes x={@x_axis} y={@y_axis} />
          <div
            :if={length(@series) > 1}
            class="mb-3 flex flex-wrap gap-x-4 gap-y-1 text-xs font-semibold text-muted-foreground"
          >
            <span :for={{_key, label, color} <- @series} class="inline-flex items-center gap-1.5">
              <span class="inline-block size-2.5 rounded-sm" style={"background: #{color}"} />{label}
            </span>
          </div>

          <.plot width={@width} height={@height}>
            <g :for={{value, ty} <- @ticks}>
              <line
                x1={@plot_left}
                x2={@plot_right}
                y1={ty}
                y2={ty}
                class="stroke-border"
                stroke-width="1"
              />
              <text
                x={@plot_left - 6}
                y={ty + 3}
                text-anchor="end"
                class="fill-muted-foreground"
                font-size="9"
              >
                {@format.(value)}
              </text>
            </g>
            <g :for={col <- @columns}>
              <%= for seg <- col.segments do %>
                <path d={bar_path(col.x, seg.y, @bar, seg.h, seg.top?)} style={"fill: #{seg.color}"} />
              <% end %>
              <rect x={col.slot_x} y="0" width={@slot} height={@baseline} fill="transparent" data-step>
                <title>{tooltip(col, @series, @values, @format, @bucket_label)}</title>
              </rect>
              <text
                :if={rem(col.i, @label_every) == 0}
                x={col.x + @bar / 2}
                y={@baseline + 15}
                text-anchor="middle"
                class="fill-muted-foreground"
                font-size="9"
              >
                {@bucket_label.(col.bucket)}
              </text>
            </g>
            <g :for={col <- @columns} :if={col.marks != []} class="marker" pointer-events="none">
              <line
                x1={col.slot_x}
                x2={col.slot_x}
                y1={@top}
                y2={@baseline}
                class="stroke-muted-foreground"
                stroke-width="1"
              />
              <circle cx={col.slot_x} cy={@top} r="2.5" class="fill-foreground" />
            </g>
            <g :if={@average} id={"#{@id}-average"} pointer-events="none">
              <line
                x1={@plot_left}
                x2={@plot_right}
                y1={@average_y}
                y2={@average_y}
                class="stroke-foreground"
                stroke-width="1.5"
                stroke-dasharray="4 3"
              />
              <text
                x={@plot_left + 4}
                y={@average_y - 4}
                font-size="9"
                class="fill-foreground font-semibold"
                paint-order="stroke"
                stroke="var(--card)"
                stroke-width="3"
                stroke-linejoin="round"
              >
                {@average.label}
              </text>
            </g>
          </.plot>
        </:chart>
        <:table>
          <thead>
            <tr>
              <.th csv="Period">Period</.th>
              <.th :for={{_key, label, _} <- @series} csv={label} right>{label}</.th>
              <.th csv="Total" right>Total</.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={col <- @columns}>
              <.td csv={col.bucket}>{@bucket_label.(col.bucket)}</.td>
              <.td
                :for={{key, _, _} <- @series}
                csv={Map.get(@values, {col.bucket, key}, 0)}
                places={@places}
                right
              >
                {display_value(Map.get(@values, {col.bucket, key}, 0), @table_format || @format)}
              </.td>
              <.td csv={col.total} places={@places} right>
                {display_value(col.total, @table_format || @format)}
              </.td>
            </tr>
          </tbody>
        </:table>
      </.switch>
    </div>
    """
  end

  @doc """
  Dot rows under a column chart, on one time axis. Each row gets one dot
  for each bucket with a count. The area of the dot follows the count, so
  sparse rows read as single dots and dense rows as a band. The columns
  on top are the sum of the rows.

  `rows` is a list of `%{label, counts, href}`: `counts` maps a bucket to a
  number, and `href` (or nil) links the label. A row can have a `note`, a
  short text at the right end of the row. `markers` is a list of
  `{bucket, title}`, drawn as lines across the columns and the rows.
  """
  attr :id, :string, required: true
  attr :buckets, :list, required: true
  attr :rows, :list, required: true
  attr :x_axis, :string, default: "Time"
  attr :y_axis, :string, default: "Group"
  attr :noun, :string, required: true, doc: "plural, for the tooltips: \"sessions\""
  attr :bucket_label, :any, required: true
  attr :markers, :list, default: []
  attr :width, :integer, default: 720

  def timeline(assigns) do
    gutter = 150
    sum_h = 56
    row_h = 18
    rows_top = @top + sum_h + 12
    width = assigns.width
    right = if Enum.any?(assigns.rows, &Map.get(&1, :note)), do: 150, else: @right
    plot_w = width - gutter - right
    n = max(length(assigns.buckets), 1)
    slot = plot_w / n
    bar = min(24, slot * 0.7)
    max_r = max(min(slot / 2 - 0.5, row_h / 2 - 1), 1.5)
    rows_bottom = rows_top + length(assigns.rows) * row_h

    totals =
      Map.new(assigns.buckets, fn b ->
        {b, assigns.rows |> Enum.map(&Map.get(&1.counts, b, 0)) |> Enum.sum()}
      end)

    {max_total, ticks} = scale(Enum.max([0 | Map.values(totals)]), true)
    peak = assigns.rows |> Enum.flat_map(&Map.values(&1.counts)) |> Enum.max(fn -> 1 end)

    columns =
      assigns.buckets
      |> Enum.with_index()
      |> Enum.map(fn {b, i} ->
        x = gutter + i * slot
        marks = for {^b, title} <- assigns.markers, do: title
        h = totals[b] / max_total * sum_h
        %{bucket: b, i: i, x: x, cx: x + slot / 2, total: totals[b], h: h, marks: marks}
      end)

    rows =
      assigns.rows
      |> Enum.with_index()
      |> Enum.map(fn {row, i} ->
        dots =
          for col <- columns, c = Map.get(row.counts, col.bucket, 0), c > 0 do
            %{cx: col.cx, r: max(1.5, max_r * :math.sqrt(c / peak)), count: c, bucket: col.bucket}
          end

        Map.merge(row, %{
          cy: rows_top + i * row_h + row_h / 2,
          dots: dots,
          short: shorten(row.label, 24)
        })
      end)

    assigns =
      assign(assigns,
        height: rows_bottom + @bottom,
        top: @top,
        gutter: gutter,
        plot_right: width - right,
        width: width,
        sum_base: @top + sum_h,
        rows_bottom: rows_bottom,
        slot: slot,
        bar: bar,
        columns: columns,
        laid_rows: rows,
        label_every: max(1, ceil(n / 6)),
        ticks: Enum.map(ticks, &{&1, @top + sum_h - &1 / max_total * sum_h})
      )

    ~H"""
    <div id={@id}>
      <.switch id={@id} label={"#{@y_axis} by #{@x_axis}"}>
        <:chart>
          <.axes x={@x_axis} y={@y_axis} />
          <.plot width={@width} height={@height}>
            <g :for={{value, ty} <- @ticks}>
              <line
                x1={@gutter}
                x2={@plot_right}
                y1={ty}
                y2={ty}
                class="stroke-border"
                stroke-width="1"
              />
              <text
                x={@gutter - 6}
                y={ty + 3}
                text-anchor="end"
                class="fill-muted-foreground"
                font-size="9"
              >
                {round(value)}
              </text>
            </g>
            <g :for={col <- @columns}>
              <rect
                x={col.x}
                y="0"
                width={@slot}
                height={@rows_bottom}
                class="fill-transparent hover:fill-foreground/5"
                data-step
              >
                <title>{timeline_tooltip(col, @rows, @noun, @bucket_label)}</title>
              </rect>
              <path
                :if={col.total > 0}
                d={bar_path(col.cx - @bar / 2, @sum_base - max(col.h, 1), @bar, max(col.h, 1), true)}
                style="fill: var(--chart-2)"
                pointer-events="none"
              />
              <text
                :if={rem(col.i, @label_every) == 0}
                x={col.cx}
                y={@rows_bottom + 15}
                text-anchor="middle"
                class="fill-muted-foreground"
                font-size="9"
              >
                {@bucket_label.(col.bucket)}
              </text>
            </g>
            <g :for={row <- @laid_rows}>
              <line
                x1={@gutter}
                x2={@plot_right}
                y1={row.cy}
                y2={row.cy}
                class="stroke-border"
                stroke-width="1"
                pointer-events="none"
              />
              <a :if={row.href} href={row.href}>
                <text
                  x={@gutter - 8}
                  y={row.cy + 3.5}
                  text-anchor="end"
                  class="fill-foreground hover:underline"
                  font-size="10"
                >
                  <title>{row.label}</title>{row.short}
                </text>
              </a>
              <text
                :if={!row.href}
                x={@gutter - 8}
                y={row.cy + 3.5}
                text-anchor="end"
                class="fill-muted-foreground"
                font-size="10"
              >
                <title>{row.label}</title>{row.short}
              </text>
              <text
                :if={row[:note]}
                x={@width - 4}
                y={row.cy + 3.5}
                text-anchor="end"
                class="fill-muted-foreground"
                font-size="10"
              >
                {row.note}
              </text>
              <circle
                :for={dot <- row.dots}
                cx={dot.cx}
                cy={row.cy}
                r={dot.r}
                style="fill: var(--chart-2)"
                class="stroke-card"
                stroke-width="1"
              >
                <title>{row.label} · {@bucket_label.(dot.bucket)}: {dot.count} {@noun}</title>
              </circle>
            </g>
            <g :for={col <- @columns} :if={col.marks != []} class="marker" pointer-events="none">
              <line
                x1={col.x}
                x2={col.x}
                y1={@top}
                y2={@rows_bottom}
                class="stroke-muted-foreground"
                stroke-width="1"
              />
              <circle cx={col.x} cy={@top} r="2.5" class="fill-foreground" />
            </g>
          </.plot>
        </:chart>
        <:table>
          <thead>
            <tr>
              <.th csv="Period">Period</.th>
              <.th csv={"All #{@noun}"} right>All</.th>
              <.th :for={row <- @rows} csv={row.label} right>{row.label}</.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={col <- @columns}>
              <.td csv={col.bucket}>{@bucket_label.(col.bucket)}</.td>
              <.td csv={col.total} right>{col.total}</.td>
              <.td :for={row <- @rows} csv={Map.get(row.counts, col.bucket, 0)} right>
                {Map.get(row.counts, col.bucket, 0)}
              </.td>
            </tr>
          </tbody>
        </:table>
      </.switch>
    </div>
    """
  end

  attr :width, :integer, required: true
  attr :height, :integer, required: true
  attr :rest, :global
  slot :inner_block, required: true

  def plot(assigns) do
    ~H"""
    <div
      class={["chart-plot", @width <= 360 && "compact"]}
      style={"--plot-width: #{@width}px"}
    >
      <svg viewBox={"0 0 #{@width} #{@height}"} class="h-auto w-full" role="img" {@rest}>
        {render_slot(@inner_block)}
      </svg>
    </div>
    <div class="chart-pan">
      <GearedWeb.CoreComponents.icon name="hero-arrows-right-left-micro" class="size-4" />
      Scroll sideways to see the full chart
    </div>
    """
  end

  attr :id, :string, required: true

  def expand(assigns) do
    ~H"""
    <button
      type="button"
      aria-controls={@id}
      phx-click={JS.dispatch("chart:expand", to: "##{@id}")}
      aria-label="Expand chart"
      title="Expand chart"
      class="chart-expand inline-flex size-10 items-center justify-center rounded-lg text-muted-foreground hover:bg-muted hover:text-foreground sm:size-8"
    >
      <GearedWeb.CoreComponents.icon name="hero-arrows-pointing-out-micro" class="size-4" />
    </button>
    """
  end

  attr :label, :string, required: true

  def close_chart(assigns) do
    ~H"""
    <div class="chart-toolbar">
      <span class="truncate text-sm font-semibold">{@label}</span>
      <button
        type="button"
        class="inline-flex items-center gap-2 rounded-lg border border-border px-3 py-2 text-sm font-medium hover:bg-muted"
      >
        <GearedWeb.CoreComponents.icon name="hero-arrows-pointing-in-micro" class="size-4" /> Close
      </button>
    </div>
    """
  end

  @doc """
  A chart and its table, with a "Chart | Table" switch. The `table` slot
  gives the `thead` and `tbody` of the table, with `th/1` and `td/1`, so
  "Copy as text" and "Download CSV" read the same rows. The switch runs
  in the browser (`Phoenix.LiveView.JS`), and its choice stays across the
  patches of the page.

  The `ChartTip` hook on the chart shows the `<title>` of the mark under the
  pointer, or of the nearest mark within 40 px, as a tooltip. A tap shows
  it too. The arrow keys move across the marks with `data-step`, in the
  order of x, and Escape hides the tooltip. A drag scrubs on a touch
  screen, unless the chart scrolls sideways.
  """
  attr :id, :string, required: true
  attr :label, :string, default: "Chart"
  slot :chart, required: true
  slot :table, required: true

  attr :controls, :boolean, default: true

  def switch(assigns) do
    ~H"""
    <div class="chart-actions mb-2 flex items-center justify-end gap-1">
      <.expand id={"#{@id}-chart"} />
      <.view_toggle :if={@controls} id={@id} charts={[@id]} />
    </div>
    <div
      id={"#{@id}-chart"}
      phx-hook="ChartTip"
      tabindex="0"
      aria-label={"#{@label}. The arrow keys read the values."}
      class="rounded-lg"
    >
      <.close_chart label={@label} />
      {render_slot(@chart)}
    </div>
    <div id={"#{@id}-table"} class="hidden">
      <div class="overflow-x-auto">
        <table id={"#{@id}-rows"} class="w-full text-xs tabular-nums">
          {render_slot(@table)}
        </table>
      </div>
      <div class="mt-3 flex flex-wrap gap-2">
        <GearedWeb.Table.copy id={"#{@id}-copy"} table={"#{@id}-rows"} />
        <GearedWeb.Table.download id={"#{@id}-csv"} table={"#{@id}-rows"} name={@id} />
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :charts, :list, required: true

  def view_toggle(assigns) do
    ~H"""
    <div
      role="group"
      aria-label="Show as"
      class="inline-flex rounded-lg bg-muted p-0.5 text-xs"
    >
      <button
        :for={{view, name} <- [chart: "Chart", table: "Table"]}
        type="button"
        id={"#{@id}-show-#{view}"}
        aria-pressed={to_string(view == :chart)}
        phx-click={show(@id, @charts, view)}
        class="min-h-10 rounded-md px-2.5 py-1 text-muted-foreground transition-colors hover:text-foreground aria-pressed:bg-accent-ink font-medium aria-pressed:text-card sm:min-h-7"
      >
        {name}
      </button>
    </div>
    """
  end

  defp show(id, charts, view) do
    {on, off} = if view == :chart, do: {"chart", "table"}, else: {"table", "chart"}

    expand = Enum.map_join(charts, ",", &".chart-expand[aria-controls='#{&1}-chart']")

    JS.dispatch("chart:show-#{on}", to: Enum.map_join(charts, ",", &"##{&1}-chart"))
    |> JS.hide(to: Enum.map_join(charts, ",", &"##{&1}-#{off}"))
    |> JS.show(to: Enum.map_join(charts, ",", &"##{&1}-#{on}"))
    |> JS.set_attribute({"data-view", on}, to: expand)
    |> JS.set_attribute({"aria-pressed", "true"}, to: "##{id}-show-#{on}")
    |> JS.set_attribute({"aria-pressed", "false"}, to: "##{id}-show-#{off}")
  end

  @doc "A header cell of a `switch/1` table. `csv` is its value in the CSV."
  attr :csv, :any, required: true
  attr :right, :boolean, default: false
  slot :inner_block, required: true

  def th(assigns) do
    ~H"""
    <th
      scope="col"
      data-csv={GearedWeb.Table.csv_text(@csv)}
      class={[
        "border-b border-border py-1.5 pr-3 font-medium text-muted-foreground",
        if(@right, do: "text-right", else: "text-left")
      ]}
    >
      {render_slot(@inner_block)}
    </th>
    """
  end

  @doc """
  A cell of a `switch/1` table. `csv` is its raw value in the CSV, so a
  number keeps its digits ("1234.5", not "$1.2K"), and `places` rounds it
  as `GearedWeb.Table.csv/2` does: 2 for money, else 4.
  """
  attr :csv, :any, required: true
  attr :places, :integer, default: 4
  attr :right, :boolean, default: false
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def td(assigns) do
    ~H"""
    <td
      data-csv={GearedWeb.Table.csv_text(@csv, @places)}
      class={["border-b border-border/60 py-1.5 pr-3", @right && "text-right", @class]}
    >
      {render_slot(@inner_block)}
    </td>
    """
  end

  @doc "The axis label of a bucket: the hour for hour buckets, else the date."
  def bucket_label(%NaiveDateTime{} = t, "hour"), do: "#{t.hour}h"
  def bucket_label(%NaiveDateTime{} = t, _bucket), do: Calendar.strftime(t, "%b %-d")

  defp shorten(label, max) do
    if String.length(label) > max, do: String.slice(label, 0, max - 1) <> "…", else: label
  end

  defp timeline_tooltip(col, rows, noun, bucket_label) do
    lines =
      for row <- rows, c = Map.get(row.counts, col.bucket, 0), c > 0, do: "#{row.label}: #{c}"

    marks = for title <- col.marks, do: "Change: #{title}"
    Enum.join(["#{bucket_label.(col.bucket)}: #{col.total} #{noun}" | lines] ++ marks, "\n")
  end

  defp display_value(nil, _format), do: "Not priced"
  defp display_value(value, format), do: format.(value)

  defp total(values, bucket, series) do
    present =
      for {key, _, _} <- series, Map.has_key?(values, {bucket, key}), do: values[{bucket, key}]

    case Enum.reject(present, &is_nil/1) do
      [] when present != [] -> nil
      numbers -> Enum.sum(numbers)
    end
  end

  # Segments from the baseline up. A 2px gap separates touching segments.
  defp segments(bucket, series, values, max, plot_h) do
    parts =
      for {key, _label, color} <- series,
          v = values[{bucket, key}] || 0,
          v > 0,
          do: {v, color}

    last = length(parts) - 1

    {segments, _} =
      parts
      |> Enum.with_index()
      |> Enum.map_reduce(0, fn {{v, color}, i}, acc ->
        bottom = y(acc, max, plot_h)
        top = y(acc + v, max, plot_h)
        gap = if i > 0, do: @gap, else: 0
        h = max(bottom - top - gap, 1)
        {%{y: bottom - gap - h, h: h, color: color, top?: i == last}, acc + v}
      end)

    segments
  end

  defp y(value, max, plot_h), do: @top + plot_h - value / max * plot_h

  # The top segment gets a 4px rounded data end. The baseline end stays square.
  defp bar_path(x, y, w, h, true) do
    r = min(4, min(w / 2, h))

    "M#{x},#{y + h} L#{x},#{y + r} Q#{x},#{y} #{x + r},#{y} L#{x + w - r},#{y} Q#{x + w},#{y} #{x + w},#{y + r} L#{x + w},#{y + h} Z"
  end

  defp bar_path(x, y, w, h, false), do: "M#{x},#{y} h#{w} v#{h} h#{-w} Z"

  defp tooltip(col, series, values, format, bucket_label) do
    lines =
      for {key, label, _} <- series,
          do: "#{label}: #{display_value(Map.get(values, {col.bucket, key}, 0), format)}"

    marks = for title <- col.marks, do: "Change: #{title}"
    Enum.join([bucket_label.(col.bucket) | lines] ++ marks, "\n")
  end

  @doc false
  # A "nice" axis: steps of 1, 2 or 5 times a power of 10, at most 4 intervals.
  def scale(max, integer \\ false)
  def scale(max, _integer) when max <= 0, do: {1, [0]}

  # The axis ends at the first step at or above the maximum, so the bars
  # fill the chart.
  def scale(max, integer) do
    raw = if integer, do: Kernel.max(max / 4, 1), else: max / 4
    magnitude = :math.pow(10, :math.floor(:math.log10(raw)))
    step = Enum.find([1, 2, 5, 10], &(&1 * magnitude >= raw)) * magnitude
    intervals = ceil(max / step)
    {step * intervals, Enum.map(0..intervals, &(&1 * step))}
  end
end
