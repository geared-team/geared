defmodule GearedWeb.Charts do
  @moduledoc """
  Server-rendered SVG charts. They update with every LiveView render.

  Each chart sits in `switch/1`, which shows it or its table. The `.Tip`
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
    {max, ticks} = scale(Enum.max([0 | totals]), assigns.integer)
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
      <.switch id={@id}>
        <:chart>
          <div
            :if={length(@series) > 1}
            class="mb-3 flex flex-wrap gap-x-4 gap-y-1 text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground"
          >
            <span :for={{_key, label, color} <- @series} class="inline-flex items-center gap-1.5">
              <span class="inline-block size-2.5 rounded-sm" style={"background: #{color}"} />{label}
            </span>
          </div>

          <svg viewBox={"0 0 #{@width} #{@height}"} class="w-full h-auto" role="img">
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
          </svg>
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
                csv={@values[{col.bucket, key}] || 0}
                places={@places}
                right
              >
                {(@table_format || @format).(@values[{col.bucket, key}] || 0)}
              </.td>
              <.td csv={col.total} places={@places} right>
                {(@table_format || @format).(col.total)}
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
      <.switch id={@id}>
        <:chart>
          <svg viewBox={"0 0 #{@width} #{@height}"} class="w-full h-auto" role="img">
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
          </svg>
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

  @doc """
  A chart and its table, with a "Chart | Table" switch. The `table` slot
  gives the `thead` and `tbody` of the table, with `th/1` and `td/1`, so
  "Copy as text" and "Download CSV" read the same rows. The switch runs
  in the browser (`Phoenix.LiveView.JS`), and its choice stays across the
  patches of the page.

  The `.Tip` hook on the chart shows the `<title>` of the mark under the
  pointer, or of the nearest mark within 40 px, as a tooltip. A tap shows
  it too. The arrow keys move across the marks with `data-step`, in the
  order of x, and Escape hides the tooltip. A drag scrubs on a touch
  screen, unless the chart scrolls sideways.
  """
  attr :id, :string, required: true
  attr :label, :string, default: "Chart"
  slot :chart, required: true
  slot :table, required: true

  def switch(assigns) do
    ~H"""
    <div class="-mt-1 mb-2 flex justify-end">
      <div
        role="group"
        aria-label="Show as"
        class="inline-flex overflow-hidden rounded-lg border border-border text-xs"
      >
        <button
          :for={{view, name} <- [chart: "Chart", table: "Table"]}
          type="button"
          id={"#{@id}-show-#{view}"}
          aria-pressed={to_string(view == :chart)}
          phx-click={show(@id, view)}
          class="px-2.5 py-1 text-muted-foreground transition-colors hover:text-foreground aria-pressed:bg-muted aria-pressed:font-semibold aria-pressed:text-foreground"
        >
          {name}
        </button>
      </div>
    </div>
    <div
      id={"#{@id}-chart"}
      phx-hook=".Tip"
      tabindex="0"
      aria-label={"#{@label}. The arrow keys read the values."}
      class="rounded-lg"
    >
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
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Tip">
      // The tooltip of the charts. The server writes the text of each mark
      // in a <title>. The hook moves it to data-tip, so the native tooltip
      // does not show on top, and shows it in one shared box.
      const box = () => {
        let el = document.getElementById("chart-tip")
        if (!el) {
          el = document.createElement("div")
          el.id = "chart-tip"
          el.className = "chart-tip"
          el.setAttribute("aria-hidden", "true")
          document.body.appendChild(el)
        }
        return el
      }
      const voice = () => {
        let el = document.getElementById("chart-tip-voice")
        if (!el) {
          el = document.createElement("div")
          el.id = "chart-tip-voice"
          el.className = "sr-only"
          el.setAttribute("aria-live", "polite")
          document.body.appendChild(el)
        }
        return el
      }
      // The distance from a point to a box, 0 inside it.
      const distance = (x, y, r) =>
        Math.hypot(Math.max(r.left - x, 0, x - r.right), Math.max(r.top - y, 0, y - r.bottom))
      const center = (el) => {
        const r = el.getBoundingClientRect()
        return [r.left + r.width / 2, r.top + r.height / 2]
      }

      export default {
        mounted() {
          this.current = null
          this.listen = {
            move: (e) => this.pointer(e),
            down: (e) => e.pointerType !== "mouse" && this.pointer(e),
            leave: (e) => e.pointerType === "mouse" && this.hide(),
            key: (e) => this.key(e),
            blur: () => this.hide(),
            outside: (e) => !this.el.contains(e.target) && this.hide(),
            escape: (e) => e.key === "Escape" && this.hide(),
            scroll: () => this.hide()
          }
          this.el.addEventListener("pointermove", this.listen.move)
          this.el.addEventListener("pointerdown", this.listen.down)
          this.el.addEventListener("pointerleave", this.listen.leave)
          this.el.addEventListener("keydown", this.listen.key)
          this.el.addEventListener("blur", this.listen.blur)
          document.addEventListener("pointerdown", this.listen.outside)
          document.addEventListener("keydown", this.listen.escape)
          window.addEventListener("scroll", this.listen.scroll, {passive: true})
          this.prepare()
        },
        updated() {
          this.hide()
          this.prepare()
        },
        destroyed() {
          document.removeEventListener("pointerdown", this.listen.outside)
          document.removeEventListener("keydown", this.listen.escape)
          window.removeEventListener("scroll", this.listen.scroll)
          this.hide()
        },
        prepare() {
          for (const title of this.el.querySelectorAll("svg title")) {
            title.parentElement.dataset.tip = title.textContent.trim()
            title.remove()
          }
          // A drag scrubs, unless an ancestor scrolls sideways: then the
          // drag must pan it, and a tap shows the tooltip.
          let scrolls = false
          for (let el = this.el; el && el !== document.body; el = el.parentElement)
            if (el.scrollWidth > el.clientWidth + 1 && getComputedStyle(el).overflowX !== "visible")
              scrolls = true
          for (const svg of this.el.querySelectorAll("svg")) {
            if (svg.scrollWidth > svg.parentElement.clientWidth + 1) scrolls = true
          }
          this.el.style.touchAction = scrolls ? "" : "pan-y"
        },
        targets() {
          return [...this.el.querySelectorAll("[data-tip]")]
        },
        pointer(e) {
          const under = document.elementFromPoint(e.clientX, e.clientY)
          let target = under && this.el.contains(under) ? under.closest("[data-tip]") : null
          if (!target) {
            let best = 40
            for (const t of this.targets()) {
              const d = distance(e.clientX, e.clientY, t.getBoundingClientRect())
              if (d < best) [best, target] = [d, t]
            }
          }
          if (target) this.show(target, e.clientX, e.clientY, false)
          else this.hide()
        },
        key(e) {
          const step = {ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1}[e.key]
          if (!step) return
          const steps = [...this.el.querySelectorAll("[data-step][data-tip]")]
            .map((el) => [el, center(el)])
            .sort((a, b) => a[1][0] - b[1][0] || a[1][1] - b[1][1])
            .map(([el]) => el)
          if (steps.length === 0) return
          e.preventDefault()
          const at = steps.indexOf(this.current)
          const next = at < 0 ? (step > 0 ? 0 : steps.length - 1) : Math.min(Math.max(at + step, 0), steps.length - 1)
          const [x, y] = center(steps[next])
          this.show(steps[next], x, y, true)
        },
        show(target, x, y, spoken) {
          if (this.current !== target) {
            this.current?.removeAttribute("data-tip-on")
            target.setAttribute("data-tip-on", "")
            this.current = target
          }
          const el = box()
          const [head, ...lines] = target.dataset.tip.split("\n")
          const title = document.createElement("div")
          title.className = "chart-tip-head"
          title.textContent = head
          const rows = lines.map((line) => {
            const row = document.createElement("div")
            const at = line.lastIndexOf(": ")
            const parts = at > 0 ? [line.slice(0, at), line.slice(at + 2)] : [line]
            for (const text of parts) {
              const cell = document.createElement("span")
              cell.textContent = text
              row.appendChild(cell)
            }
            row.className = parts.length > 1 ? "chart-tip-row" : "chart-tip-line"
            return row
          })
          el.replaceChildren(title, ...rows)
          el.dataset.on = ""
          el.owner = this.el
          const r = el.getBoundingClientRect()
          const gap = 14
          const left = x + gap + r.width > window.innerWidth ? x - gap - r.width : x + gap
          const top = y + gap + r.height > window.innerHeight ? y - gap - r.height : y + gap
          el.style.left = `${Math.max(left, 4)}px`
          el.style.top = `${Math.max(top, 4)}px`
          if (spoken) voice().textContent = target.dataset.tip.replace(/\n/g, ", ")
        },
        // The box is shared: a chart hides it only when it shows its mark.
        hide() {
          this.current?.removeAttribute("data-tip-on")
          this.current = null
          const el = document.getElementById("chart-tip")
          if (el && el.owner === this.el) delete el.dataset.on
        }
      }
    </script>
    """
  end

  defp show(id, view) do
    {on, off} = if view == :chart, do: {"chart", "table"}, else: {"table", "chart"}

    JS.hide(to: "##{id}-#{off}")
    |> JS.show(to: "##{id}-#{on}")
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

  defp total(values, bucket, series),
    do: Enum.reduce(series, 0, fn {key, _, _}, acc -> acc + (values[{bucket, key}] || 0) end)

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
      for {key, label, _} <- series, do: "#{label}: #{format.(values[{col.bucket, key}] || 0)}"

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
