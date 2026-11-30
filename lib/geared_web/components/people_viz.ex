defmodule GearedWeb.PeopleViz do
  @moduledoc """
  The charts of the people pages, rendered as SVG on the server, like
  `GearedWeb.Viz`.

  - `person_map/1`: each person at their human hours and deliveries, with
    the ratio rays of the leverage map. The color is the escape rate, and a
    ring marks a low confidence value.
  - `trend_line/1`: one metric of one person for each week.
  - `stacked_area/1`: the agent and model mix of a team over time.
  - `sparkline/1`: the active days of each of the last weeks.
  - `share_dots/1`: the share of a person next to the team median.
  """

  use Phoenix.Component

  alias GearedWeb.Viz

  @escape_bins [
    {1, "0%"},
    {2, "under 10%"},
    {3, "10% to 25%"},
    {4, "25% or more"}
  ]

  @doc """
  The bin of an escape rate on the orange ramp `--escape-1` to `--escape-4`:
  1 for 0%, 2 under 10%, 3 from 10% to 25%, 4 from 25%. Nil without an
  escape rate.
  """
  def escape_bin(nil), do: nil
  def escape_bin(rate) when rate == 0, do: 1
  def escape_bin(rate) when rate < 0.1, do: 2
  def escape_bin(rate) when rate < 0.25, do: 3
  def escape_bin(_rate), do: 4

  defp escape_color(rate) do
    case escape_bin(rate) do
      nil -> "var(--muted-foreground)"
      bin -> "var(--escape-#{bin})"
    end
  end

  attr :id, :string, required: true

  attr :people, :list,
    required: true,
    doc: "maps with `label`, `title`, `hours`, `deliveries`, `escape` and `small`"

  attr :labels, :integer, default: 5, doc: "how many people with the most deliveries get a label"

  def person_map(assigns) do
    {w, h, l, r, t, b} = {760, 380, 60, 120, 16, 36}
    people = assigns.people
    xmax = max(1.0, (people |> Enum.map(& &1.hours) |> Enum.max(fn -> 0 end)) * 1.15)
    ymax = max(1.0, (people |> Enum.map(& &1.deliveries) |> Enum.max(fn -> 0 end)) * 1.15)
    sx = fn x -> l + x / xmax * (w - l - r) end
    sy = fn y -> h - b - y / ymax * (h - t - b) end

    dots =
      people
      |> Enum.sort_by(&{not &1.small, &1.deliveries})
      |> Enum.map(
        &Map.merge(&1, %{
          cx: sx.(&1.hours),
          cy: sy.(&1.deliveries),
          color: escape_color(&1.escape)
        })
      )

    labels =
      dots
      |> Enum.sort_by(&(-&1.deliveries))
      |> Enum.take(assigns.labels)
      |> Enum.sort_by(& &1.cy)
      |> Enum.map_reduce(-100, fn d, last ->
        y = max(d.cy + 4, last + 14)
        {%{text: d.label, x: d.cx + 10, y: y, dot: {d.cx, d.cy}, moved: y - d.cy > 6}, y}
      end)
      |> elem(0)

    assigns =
      assign(assigns,
        w: w,
        h: h,
        l: l,
        origin: {sx.(0), sy.(0)},
        right: w - r,
        top: t,
        bottom: h - b,
        rays: Viz.rays(xmax, ymax, sx, sy),
        dots: dots,
        point_labels: labels,
        xticks: Enum.map(Viz.ticks(xmax), &{&1, sx.(&1)}),
        yticks: Enum.map(Viz.ticks(ymax), &{&1, sy.(&1)}),
        bins: @escape_bins
      )

    ~H"""
    <figure id={@id} class="space-y-2">
      <svg
        viewBox={"0 0 #{@w} #{@h}"}
        class="h-auto w-full"
        role="img"
        aria-label="Human hours and deliveries of each person. The people table has the values."
      >
        <g :for={{v, y} <- @yticks}>
          <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
          <text x={@l - 8} y={y + 3} text-anchor="end" font-size="10" class="fill-muted-foreground">
            {v}
          </text>
        </g>
        <text
          :for={{v, x} <- @xticks}
          x={x}
          y={@bottom + 16}
          text-anchor="middle"
          font-size="10"
          class="fill-muted-foreground"
        >
          {v} h
        </text>
        <text
          x={@right}
          y={@bottom + 30}
          text-anchor="end"
          font-size="10"
          class="fill-muted-foreground"
        >
          human hours
        </text>
        <text
          transform={"rotate(-90 14 #{(@top + @bottom) / 2})"}
          x="14"
          y={(@top + @bottom) / 2}
          text-anchor="middle"
          font-size="10"
          class="fill-muted-foreground"
        >
          deliveries of interactive sessions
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
            class="fill-muted-foreground"
          >
            {ray.label}
          </text>
        </g>
        <g :for={dot <- @dots} class="group">
          <title>{dot.title}</title>
          <circle cx={dot.cx} cy={dot.cy} r="12" fill="transparent" />
          <circle
            :if={dot.small}
            cx={dot.cx}
            cy={dot.cy}
            r="5"
            class="fill-card transition-[r] group-hover:[r:7]"
            stroke-width="2"
            style={"stroke: #{dot.color}"}
          />
          <circle
            :if={!dot.small}
            cx={dot.cx}
            cy={dot.cy}
            r="6"
            class="stroke-card transition-[r] group-hover:[r:8]"
            stroke-width="2"
            style={"fill: #{dot.color}"}
          />
        </g>
        <line
          :for={label <- @point_labels}
          :if={label.moved}
          x1={elem(label.dot, 0) + 5}
          y1={elem(label.dot, 1) + 3}
          x2={label.x - 2}
          y2={label.y - 4}
          class="stroke-muted-foreground"
          stroke-width="1"
        />
        <text
          :for={label <- @point_labels}
          x={label.x}
          y={label.y}
          font-size="11"
          paint-order="stroke"
          stroke-width="3"
          stroke-linejoin="round"
          class="fill-foreground stroke-card font-medium"
        >
          {label.text}
        </text>
      </svg>
      <figcaption class="flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-muted-foreground">
        <span>{GearedWeb.Metrics.name(:escape_rate)}:</span>
        <span :for={{bin, label} <- @bins} class="inline-flex items-center gap-1.5">
          <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
            <circle cx="6" cy="6" r="5" style={"fill: var(--escape-#{bin})"} />
          </svg>
          {label}
        </span>
        <span class="inline-flex items-center gap-1.5">
          <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
            <circle cx="6" cy="6" r="5" style="fill: var(--muted-foreground)" />
          </svg>
          no delivery
        </span>
        <span class="inline-flex items-center gap-1.5">
          <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
            <circle
              cx="6"
              cy="6"
              r="4"
              class="fill-card"
              stroke-width="2"
              style="stroke: var(--muted-foreground)"
            />
          </svg>
          ring: low confidence
        </span>
      </figcaption>
    </figure>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "the name of the metric for screen readers"
  attr :points, :list, required: true, doc: "`{until, value, small?}`, oldest first"
  attr :format, :any, required: true
  attr :axis_format, :any, default: nil, doc: "formats the axis ticks, `format` by default"

  def trend_line(assigns) do
    {w, h, l, r, t, b} = {360, 150, 48, 60, 10, 24}
    points = assigns.points
    values = for {_, v, _} <- points, v != nil, do: v
    {max, ticks} = GearedWeb.Charts.scale(Enum.max([0 | values]) * 1.1)
    n = max(length(points) - 1, 1)
    sx = fn i -> l + i * (w - l - r) / n end
    sy = fn v -> h - b - v / max * (h - t - b) end

    dots =
      for {{until, v, small}, i} <- Enum.with_index(points), v != nil do
        %{x: sx.(i), y: sy.(v), small: small, until: until, value: v}
      end

    # A week without a value breaks the line.
    paths =
      points
      |> Enum.with_index()
      |> Enum.chunk_by(fn {{_, v, _}, _} -> is_nil(v) end)
      |> Enum.reject(fn [{{_, v, _}, _} | _] -> is_nil(v) end)
      |> Enum.map(fn chunk ->
        Enum.map_join(chunk, " ", fn {{_, v, _}, i} -> "#{sx.(i)},#{sy.(v)}" end)
      end)

    assigns =
      assign(assigns,
        w: w,
        h: h,
        l: l,
        right: w - r,
        bottom: h - b,
        dots: dots,
        paths: paths,
        last: List.last(dots),
        yticks: Enum.map(ticks, &{&1, sy.(&1)}),
        xlabels:
          for(
            {{until, _, _}, i} <- Enum.with_index(points),
            rem(length(points) - 1 - i, 2) == 0,
            do: {Calendar.strftime(until, "%b %-d"), sx.(i)}
          )
      )

    ~H"""
    <svg id={@id} viewBox={"0 0 #{@w} #{@h}"} class="h-auto w-full" role="img" aria-label={@label}>
      <g :for={{v, y} <- @yticks}>
        <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
        <text x={@l - 6} y={y + 3} text-anchor="end" font-size="10" class="fill-muted-foreground">
          {(@axis_format || @format).(v)}
        </text>
      </g>
      <text
        :for={{label, x} <- @xlabels}
        x={x}
        y={@bottom + 16}
        text-anchor="middle"
        font-size="10"
        class="fill-muted-foreground"
      >
        {label}
      </text>
      <polyline
        :for={path <- @paths}
        points={path}
        fill="none"
        stroke-width="2"
        stroke-linejoin="round"
        stroke-linecap="round"
        style="stroke: var(--chart-1)"
      />
      <g :for={dot <- @dots}>
        <title>
          Week to {Calendar.strftime(dot.until, "%b %-d")}: {@format.(dot.value)}{if dot.small,
            do: ", low confidence"}
        </title>
        <circle cx={dot.x} cy={dot.y} r="12" fill="transparent" />
        <circle
          cx={dot.x}
          cy={dot.y}
          r="4"
          stroke-width="2"
          class={if dot.small, do: "fill-card", else: "stroke-card"}
          style={if dot.small, do: "stroke: var(--chart-1)", else: "fill: var(--chart-1)"}
        />
      </g>
      <text
        :if={@last}
        x={@last.x + 8}
        y={@last.y + 4}
        font-size="11"
        class="fill-foreground font-medium"
      >
        {@format.(@last.value)}
      </text>
    </svg>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :buckets, :list, required: true
  attr :series, :list, required: true, doc: "`{key, label, css_color}`, bottom first"
  attr :values, :map, required: true, doc: "`{bucket, key}` => number"
  attr :format, :any, required: true
  attr :bucket_label, :any, required: true

  def stacked_area(assigns) do
    {w, h, l, r, t, b} = {1100, 220, 52, 16, 10, 24}
    %{buckets: buckets, series: series, values: values} = assigns
    value = fn bucket, key -> Map.get(values, {bucket, key}, 0) end

    totals =
      Enum.map(buckets, fn bk -> Enum.sum_by(series, fn {k, _, _} -> value.(bk, k) end) end)

    {max, ticks} = GearedWeb.Charts.scale(Enum.max([0 | totals]))
    n = max(length(buckets) - 1, 1)
    sx = fn i -> l + i * (w - l - r) / n end
    sy = fn v -> h - b - v / max * (h - t - b) end
    indexed = Enum.with_index(buckets)

    {layers, _} =
      Enum.map_reduce(series, Map.new(buckets, &{&1, 0}), fn {key, label, color}, base ->
        top = Map.new(buckets, &{&1, base[&1] + value.(&1, key)})
        upper = Enum.map(indexed, fn {bk, i} -> "#{sx.(i)},#{sy.(top[bk])}" end)

        lower =
          indexed |> Enum.reverse() |> Enum.map(fn {bk, i} -> "#{sx.(i)},#{sy.(base[bk])}" end)

        {%{
           key: key,
           label: label,
           color: color,
           area: Enum.join(upper ++ lower, " "),
           line: Enum.join(upper, " ")
         }, top}
      end)

    slot = (w - l - r) / max(length(buckets), 1)

    assigns =
      assign(assigns,
        w: w,
        h: h,
        l: l,
        right: w - r,
        bottom: h - b,
        layers: layers,
        yticks: Enum.map(ticks, &{&1, sy.(&1)}),
        columns:
          for {bk, i} <- indexed do
            %{
              x: sx.(i) - slot / 2,
              w: slot,
              title:
                Enum.map_join(Enum.reverse(series), "\n", fn {k, label, _} ->
                  "#{assigns.format.(value.(bk, k))} #{label}"
                end),
              bucket: bk
            }
          end,
        xlabels:
          for(
            {bk, i} <- indexed,
            rem(length(buckets) - 1 - i, max(1, ceil(length(buckets) / 6))) == 0,
            do: {assigns.bucket_label.(bk), sx.(i)}
          )
      )

    ~H"""
    <figure id={@id} class="space-y-2">
      <svg
        viewBox={"0 0 #{@w} #{@h}"}
        class="h-auto w-full"
        role="img"
        aria-label={"#{@label}. The table view below has the values."}
      >
        <g :for={{v, y} <- @yticks}>
          <line x1={@l} x2={@right} y1={y} y2={y} class="stroke-border" stroke-width="1" />
          <text x={@l - 6} y={y + 3} text-anchor="end" font-size="10" class="fill-muted-foreground">
            {@format.(v)}
          </text>
        </g>
        <text
          :for={{label, x} <- @xlabels}
          x={x}
          y={@bottom + 16}
          text-anchor="middle"
          font-size="10"
          class="fill-muted-foreground"
        >
          {label}
        </text>
        <g :for={layer <- @layers}>
          <polygon points={layer.area} style={"fill: #{layer.color}; opacity: 0.22"} />
          <polyline
            points={layer.line}
            fill="none"
            stroke-width="2"
            stroke-linejoin="round"
            style={"stroke: #{layer.color}"}
          />
        </g>
        <rect
          :for={c <- @columns}
          x={c.x}
          y="0"
          width={c.w}
          height={@bottom}
          fill="transparent"
          class="hover:fill-[color-mix(in_oklab,var(--foreground)_6%,transparent)]"
        >
          <title>{@bucket_label.(c.bucket)}&#10;{c.title}</title>
        </rect>
      </svg>
      <div class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
        <span :for={layer <- Enum.reverse(@layers)} class="inline-flex items-center gap-1.5">
          <span class="inline-block size-2.5 rounded-sm" style={"background: #{layer.color}"} />
          {layer.label}
        </span>
      </div>
      <details id={"#{@id}-table"} class="text-xs">
        <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
          Table view
        </summary>
        <div class="overflow-x-auto">
          <table class="mt-2 w-full">
            <thead>
              <tr class="text-left text-muted-foreground">
                <th class="py-1 pr-3 font-medium">Period</th>
                <th :for={layer <- Enum.reverse(@layers)} class="py-1 pr-3 text-right font-medium">
                  {layer.label}
                </th>
              </tr>
            </thead>
            <tbody>
              <tr :for={bk <- @buckets} class="border-t border-border">
                <td class="py-1 pr-3 text-muted-foreground">{@bucket_label.(bk)}</td>
                <td :for={layer <- Enum.reverse(@layers)} class="py-1 pr-3 text-right tabular-nums">
                  {@format.(Map.get(@values, {bk, layer.key}, 0))}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </details>
    </figure>
    """
  end

  @doc """
  A bar for each value, oldest first: by default the active days of each
  week, from 0 to 7. `max` is the value of a full bar, and `label` names
  the values.
  """
  attr :id, :string, required: true
  attr :weeks, :list, required: true
  attr :max, :integer, default: 7
  attr :label, :string, default: "Active days per week"

  def sparkline(assigns) do
    full = max(assigns.max, 1)

    assigns =
      assign(assigns,
        bars: for({v, i} <- Enum.with_index(assigns.weeks), do: {i, max(v / full * 16, 1), v}),
        width: length(assigns.weeks) * 6
      )

    ~H"""
    <svg
      id={@id}
      width={@width}
      height="16"
      viewBox={"0 0 #{@width} 16"}
      role="img"
      aria-label={"#{@label}, #{length(@weeks)} bars: #{Enum.join(@weeks, ", ")}"}
      class="inline-block shrink-0 align-middle"
    >
      <title>{@label}, oldest first: {Enum.join(@weeks, ", ")}</title>
      <rect
        :for={{i, height, v} <- @bars}
        x={i * 6}
        y={16 - height}
        width="4"
        height={height}
        rx="1"
        fill={if(v > 0, do: "var(--chart-2)", else: "var(--border)")}
      />
    </svg>
    """
  end

  @doc """
  A track from 0% to 100% with a dot at the share of the person and a
  tick at the team median. Either can be nil.
  """
  attr :id, :string, required: true
  attr :share, :any, required: true
  attr :median, :any, required: true

  def share_dots(assigns) do
    ~H"""
    <svg
      id={@id}
      width="120"
      height="14"
      viewBox="0 0 120 14"
      role="img"
      aria-label={"Person #{pct(@share)}, team median #{pct(@median)}"}
      class="block shrink-0"
    >
      <line
        x1="4"
        x2="116"
        y1="7"
        y2="7"
        stroke="var(--border)"
        stroke-width="2"
        stroke-linecap="round"
      />
      <line
        :if={@median}
        x1={4 + @median * 112}
        x2={4 + @median * 112}
        y1="1"
        y2="13"
        stroke="var(--muted-foreground)"
        stroke-width="2"
      />
      <circle :if={@share} cx={4 + @share * 112} cy="7" r="4" fill="var(--accent-ink)" />
    </svg>
    """
  end

  defp pct(nil), do: "not known"
  defp pct(share), do: "#{round(share * 100)}%"
end
