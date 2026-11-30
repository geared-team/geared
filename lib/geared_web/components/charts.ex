defmodule GearedWeb.Charts do
  @moduledoc """
  Server-rendered SVG charts. They need no JavaScript, so they update with
  every LiveView render.
  """

  use Phoenix.Component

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
        %{bucket: bucket, i: i, x: x, slot_x: @left + i * slot, segments: segments, marks: marks}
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
        baseline: @top + plot_h
      )

    ~H"""
    <div id={@id}>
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
          <rect x={col.slot_x} y="0" width={@slot} height={@baseline} fill="transparent">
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
      </svg>
    </div>
    """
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
