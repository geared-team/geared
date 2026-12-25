defmodule GearedWeb.WeeklyCharts do
  use GearedWeb, :html
  alias Geared.Analytics
  alias Geared.Analytics.Overview
  alias GearedWeb.{ChartPeople, ChartLinks}

  @rates [spend_per_delivery: "Spend per merge", ratio: "Interactive merges per human hour"]
  @columns [
             deliveries: "Merges",
             human_hours: "Human hours",
             agent_hours: "Agent hours",
             spend: "Spend"
           ] ++ @rates

  def load(id, f, _) do
    weeks =
      Geared.Repo.query!(
        """
        SELECT greatest(d AT TIME ZONE $3, $1), least((d + interval '1 week') AT TIME ZONE $3, $2),
          greatest(d::date, ($1 AT TIME ZONE $3)::date),
          least(d::date + 6, (($2 - interval '1 microsecond') AT TIME ZONE $3)::date), d AT TIME ZONE $3 >= $1 AND (d + interval '1 week') AT TIME ZONE $3 <= $2
        FROM generate_series(date_trunc('week', $1::timestamptz AT TIME ZONE $3),
          $2::timestamptz AT TIME ZONE $3, interval '1 week') d
        WHERE d AT TIME ZONE $3 < $2 ORDER BY d DESC LIMIT 9
        """,
        [f.since, f.until, Analytics.timezone()]
      ).rows

    series =
      weeks
      |> Enum.take(8)
      |> Enum.reverse()
      |> Task.async_stream(
        fn [a, b, date, last, full] ->
          window = %{f | since: a, until: b}

          values =
            if id == "P1",
              do: Overview.overview(window).total,
              else: Map.new(ChartPeople.rows(window), &{&1.person, &1})

          %{
            from: Date.to_iso8601(date),
            to: Date.to_iso8601(last),
            label: Calendar.strftime(date, "%b %-d") <> if(full, do: "", else: "*"),
            values: values
          }
        end,
        max_concurrency: 2,
        timeout: :infinity
      )
      |> Enum.map(fn {:ok, w} -> w end)

    totals = if id == "P1", do: Overview.overview(f).total, else: ChartPeople.rows(f)
    %{series: series, totals: totals, truncated: length(weeks) > 8}
  end

  def chart(assigns) do
    assigns = assign(assigns, rates: @rates, columns: @columns)

    ~H"""
    <section
      id="weekly-chart"
      class="space-y-5 rounded-xl border border-border bg-card p-5 text-sm tabular-nums"
    >
      <p class="text-xs text-muted-foreground">
        {if @data.truncated, do: "Latest eight weeks. "}Weeks start on Monday in {Analytics.timezone()}. * marks a partial week. Totals cover the selected period.
        A dash means the rate is unavailable.
      </p>
      <%= cond do %>
        <% @id == "P1" -> %>
          <div class="grid grid-cols-1 gap-8 md:grid-cols-2">
            <div :for={{key, label} <- @rates} class="@container">
              <h3>{label}</h3>
              <strong class="text-2xl">{display(key, @data.totals[key])}</strong>
              <GearedWeb.Charts.axes
                x="Week starting"
                y={if key == :ratio, do: "Interactive merges per human hour", else: "USD per merge"}
              />
              <.bars series={@data.series} metric={key} />
            </div>
          </div>
          <p>
            {usd(@data.totals.spend)} across {@data.totals.deliveries} merges. {@data.totals.interactive} interactive merges in {display(
              :human_hours,
              @data.totals.human_hours
            )} human hours.
          </p>
        <% @data.totals == [] -> %>
          <p>No activity in this period.</p>
        <% @id == "P2" -> %>
          <div class="overflow-auto">
            <GearedWeb.Charts.axes
              x="Week, oldest first"
              y="Column value on each person’s own scale"
            />
            <table class="w-full text-right">
              <thead>
                <tr>
                  <th class="text-left">Person</th><th
                    :for={{_, label} <- @columns}
                    class="px-2 text-xs"
                  >
                    {label}
                  </th>
                </tr>
              </thead>
              <tbody>
                <tr :for={r <- @data.totals} class="border-t border-border">
                  <td class="py-3 text-left">
                    <.link navigate={~p"/people/#{r.person}?#{@query}"} class="hover:underline">{r.person}</.link>
                  </td>
                  <td :for={{key, _} <- @columns} class="px-2">
                    {display(key, r[key])}
                    <.bars series={@data.series} person={r.person} metric={key} />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <.link patch={ChartLinks.path("6", @query)} class="font-medium hover:underline">Select people to compare</.link>
        <% true -> %>
          <.variation {assigns} />
      <% end %>
    </section>
    """
  end

  defp bars(assigns) do
    key = assigns.metric

    values =
      for w <- assigns.series do
        v = if assigns[:person], do: get_in(w.values, [assigns.person, key]), else: w.values[key]
        {w.label, v}
      end

    assigns =
      assign(assigns,
        values: values,
        metric_label: Keyword.fetch!(@columns, key),
        name: assigns[:person] || "Weekly total",
        peak: Enum.max([0.00001 | Enum.map(values, fn {_, v} -> v || 0 end)]),
        small: !!assigns[:person]
      )

    ~H"""
    <div
      tabindex="0"
      aria-label={"#{@name}, #{@metric_label}. Use the arrow keys for weekly values."}
      data-series
      class={[
        if(@small,
          do: "flex h-6 items-end justify-end gap-1",
          else:
            "mt-5 grid grid-cols-[auto_1fr_auto] items-center gap-x-3 gap-y-2 @lg:flex @lg:h-44 @lg:gap-1"
        )
      ]}
    >
      <div
        :for={{label, n} <- @values}
        data-step
        data-tip={"#{@name} · Week starting: #{label} · #{@metric_label}: #{display(@metric,n)}"}
        class={[
          "text-xs",
          if(@small,
            do: "flex h-full w-2 flex-col justify-end",
            else:
              "col-span-full grid grid-cols-subgrid items-center text-right @lg:flex @lg:h-full @lg:flex-1 @lg:flex-col @lg:items-stretch @lg:justify-end @lg:text-center"
          )
        ]}
      >
        <span :if={!@small} class="order-last @lg:order-none">{display(@metric, n)}</span>
        <div
          class={[
            "h-(--bar) rounded-t-sm",
            !@small && "@max-lg:h-2 @max-lg:w-(--bar) @max-lg:rounded-sm",
            if(n, do: "bg-teal-600", else: "bg-muted")
          ]}
          style={"--bar: #{max(2, (n || 0) / @peak * 76)}%"}
        >
        </div>
        <span
          :if={!@small}
          class="order-first whitespace-nowrap text-muted-foreground @lg:order-none @lg:mt-1"
        >{label}</span>
      </div>
    </div>
    """
  end

  defp variation(assigns) do
    dots =
      for w <- assigns.data.series, {name, %{ratio: v}} when is_number(v) <- w.values do
        q = Map.merge(Map.delete(assigns.query, :range), %{from: w.from, to: w.to})

        %{name: name, week: w.label, value: v, path: ~p"/people/#{name}?#{q}"}
      end

    peak = Enum.max(Enum.map(dots, & &1.value), fn -> 1 end)
    key = if assigns.id == "C1", do: :week, else: :name

    labels =
      if key == :week,
        do: Enum.map(assigns.data.series, & &1.label),
        else: Enum.map(assigns.data.totals, & &1.person)

    groups = Enum.group_by(dots, &Map.fetch!(&1, key))

    rows =
      for label <- labels do
        points = Map.get(groups, label, []) |> Enum.sort_by(&{&1.value, &1.name})

        {marks, lanes} =
          Enum.map_reduce(points, [], fn p, ends ->
            x = 100 * p.value / peak
            lane = Enum.find_index(ends, &(&1 + 3 < x)) || length(ends)

            {Map.merge(p, %{x: x, lane: lane}),
             if(lane == length(ends), do: ends ++ [x], else: List.replace_at(ends, lane, x))}
          end)

        {label, marks, max(1, length(lanes))}
      end

    assigns = assign(assigns, rows: rows, peak: peak)

    ~H"""
    <p>
      Each dot shows one person's interactive merges per human hour for one week. Select a dot to open that week. The link includes full calendar days.
    </p>
    <div class="overflow-auto">
      <GearedWeb.Charts.axes
        x="Interactive merges per human hour"
        y={if @id == "C1", do: "Week starting", else: "Person"}
      />
      <div class="min-w-[640px]">
        <div class="ml-44 mr-4 flex justify-between text-xs text-muted-foreground">
          <span :for={i <- 0..4}>{display(:ratio, @peak * i / 4)}</span>
        </div>
        <div
          :for={{label, points, height} <- @rows}
          class="flex items-center border-b border-border py-2"
        >
          <span class="w-44 truncate" title={label}>{label}</span>
          <div class="relative mr-4 flex-1" style={"height: #{height*16}px"}>
            <span :if={points == []}>—</span>
            <div
              :if={@id == "C10" and points != []}
              class="absolute top-2 h-px bg-muted-foreground"
              style={"left: #{hd(points).x}%;width: #{List.last(points).x-hd(points).x}%"}
            >
            </div>
            <.link
              :for={p <- points}
              navigate={p.path}
              data-tip={"#{p.name} · Week starting: #{p.week} · Interactive merges per human hour: #{display(:ratio,p.value)}"}
              aria-label={"#{p.name} · #{p.week} · #{display(:ratio,p.value)}"}
              class="absolute size-3 -translate-x-1/2 rounded-full bg-teal-600 hover:ring-4 hover:ring-teal-500/30"
              style={"left: #{p.x}%;top: #{2+p.lane*16}px"}
            ><span class="sr-only">{p.name}</span></.link>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp display(_, nil), do: "—"
  defp display(k, n) when k in [:spend, :spend_per_delivery], do: usd(n)
  defp display(:deliveries, n), do: n
  defp display(_, n), do: :erlang.float_to_binary(n * 1.0, decimals: 2)
end
