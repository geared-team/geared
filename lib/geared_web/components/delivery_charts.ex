defmodule GearedWeb.DeliveryCharts do
  use GearedWeb, :html

  alias Geared.Analytics
  alias Geared.Analytics.{Outcomes, Overview, Stats}
  alias GearedWeb.{ChartLinks, DateRange, DeliveryViz}

  def load("C4", filters, _params) do
    changes = Outcomes.merged(filters)
    [since, until] = Analytics.local_times([filters.since, filters.until])
    %{changes: changes, since: since, until: until, bucket: DeliveryViz.bucket(since, until)}
  end

  def load(id, filters, _params) when id in ["C7", "P4"] do
    buckets = Analytics.buckets(filters, "day")

    spend =
      Geared.Rollups.all(
        "session_hours",
        filters,
        """
        SELECT ((hour AT TIME ZONE 'UTC') AT TIME ZONE $9)::date AS day,
          CASE WHEN sum(requests) = 0 THEN 0 ELSE sum(cost) END AS spend,
          sum(priced) < sum(requests) AS incomplete
        FROM rows WHERE events > 0 GROUP BY 1
        """,
        [Analytics.timezone()],
        hours: true
      )
      |> Map.new(&{&1.day, &1})

    merges =
      filters
      |> Overview.delivery_rows()
      |> Enum.map(& &1.at)
      |> Analytics.local_times()
      |> Enum.frequencies_by(&NaiveDateTime.to_date/1)

    for bucket <- buckets do
      date = NaiveDateTime.to_date(bucket)
      row = Map.get(spend, date, %{spend: 0, incomplete: false})
      count = Map.get(merges, date, 0)

      %{
        date: date,
        spend: row.spend,
        incomplete: row.incomplete,
        merges: count,
        observed: Map.has_key?(spend, date),
        rate: if(count > 0 && row.spend, do: row.spend / count)
      }
    end
  end

  def chart(%{id: "C4"} = assigns), do: costs(assigns)

  def chart(assigns) do
    events = DateRange.events(assigns.range)
    last = events.local && NaiveDateTime.to_date(events.local)
    first = assigns.range.first

    days =
      for d <- assigns.data do
        covered =
          d.observed ||
            (first && last && Date.compare(d.date, first) != :lt &&
               Date.compare(d.date, last) != :gt)

        day = if covered, do: d, else: %{d | spend: nil, rate: nil}
        Map.put(day, :label, day_label(day))
      end

    assigns =
      assign(assigns,
        days: days,
        query: if(assigns.lead, do: assigns.query, else: Map.delete(assigns.query, :person))
      )

    ~H"""
    <p :if={Enum.any?(@days, & &1.incomplete)} class="mb-3 text-xs text-muted-foreground">
      Some requests have no price. Totals include only priced requests.
    </p>
    <div :if={@days == []} class="py-8 text-center text-muted-foreground">No days in this range.</div>
    <.calendar :if={@days != [] && @id == "C7"} days={@days} query={@query} />
    <.trend :if={@days != [] && @id == "P4"} days={@days} query={@query} />
    """
  end

  defp day_label(d) do
    cost = if d.spend, do: usd(d.spend), else: "No spend data"
    rate = if d.rate, do: " · Spend per merge: #{usd(d.rate)}", else: ""
    "#{Calendar.strftime(d.date, "%a, %b %-d, %Y")} · Spend: #{cost} · Merges: #{d.merges}#{rate}"
  end

  defp day_path(query, date) do
    query =
      query
      |> Map.delete(:range)
      |> Map.merge(%{from: Date.to_iso8601(date), to: Date.to_iso8601(date)})

    ChartLinks.path("C7", query)
  end

  defp calendar(assigns) do
    peak = Enum.max_by(assigns.days, &(&1.spend || 0)).spend || 0
    assigns = assign(assigns, peak: peak, offset: Date.day_of_week(hd(assigns.days).date))

    ~H"""
    <p class="mb-4 text-sm text-muted-foreground">
      Darker days have higher spend. Gray means no spend data. Sessions and merges can occur on different days.
    </p>
    <GearedWeb.Charts.axes x="Day of week" y="Week" />
    <div class="max-h-[36rem] overflow-auto">
      <div class="grid min-w-[32rem] grid-cols-7 gap-1.5 text-xs tabular-nums">
        <div
          :for={name <- ~w(Mon Tue Wed Thu Fri Sat Sun)}
          class="sticky top-0 z-10 bg-card py-2 text-center text-muted-foreground"
        >
          {name}
        </div>
        <.link
          :for={{d, i} <- Enum.with_index(@days)}
          navigate={day_path(@query, d.date)}
          data-tip={d.label}
          aria-label={d.label}
          style={cell_style(d, @peak, if(i == 0, do: @offset))}
          class="flex flex-col gap-1 rounded-md border border-border/40 p-2 transition hover:ring-2 hover:ring-foreground focus-visible:ring-2 sm:min-h-20"
        >
          <span>{Calendar.strftime(d.date, if(i == 0 or d.date.day == 1, do: "%b %-d", else: "%-d"))}</span>
          <strong class="self-end text-sm">{if d.spend, do: usd_short(d.spend), else: "N/A"}</strong>
          <span :if={d.spend || d.merges > 0}>{d.merges} merged</span>
        </.link>
      </div>
    </div>
    <p :if={length(@days) > 1} class="mt-3 text-xs text-muted-foreground">
      Select a day to see its totals.
    </p>
    <div :if={length(@days) == 1} class="mt-3 flex flex-wrap gap-4 text-sm">
      <span>{hd(@days).label}</span>
      <.link navigate={ChartLinks.path("C4", @query)} class="text-accent-ink hover:underline">Inspect merged pull requests</.link>
    </div>
    """
  end

  defp cell_style(d, peak, col) do
    level = if peak > 0 && d.spend, do: :math.sqrt(max(d.spend, 0) / peak), else: 0
    color = if d.spend, do: "hsl(38 90% #{97 - 67 * level}%)", else: "var(--muted)"

    "grid-column: #{col || "auto"};background:#{color};color:#{cond do
      is_nil(d.spend) -> "inherit"
      level > 0.76 -> "white"
      true -> "#311c04"
    end}"
  end

  defp trend(assigns) do
    days = assigns.days
    rates = for d <- days, d.rate, do: d.rate
    mean = Stats.mean(rates)

    limits =
      if length(rates) >= 20 do
        sd = :math.sqrt(Enum.sum_by(rates, &((&1 - mean) ** 2)) / (length(rates) - 1))
        [max(0, mean - 2 * sd), mean + 2 * sd]
      else
        []
      end

    count = Enum.sum_by(days, & &1.merges)

    period =
      if count > 0 && Enum.all?(days, &(&1.spend || &1.merges == 0)),
        do: Enum.sum_by(days, &(&1.spend || 0)) / count

    peak = Enum.max([0.01 | limits ++ rates])
    y = fn rate -> 190 - 170 * rate / peak end
    points = Enum.zip(days, [nil | days])

    assigns =
      assign(assigns,
        mean: mean,
        limits: limits,
        period: period,
        peak: peak,
        y: y,
        points: points
      )

    ~H"""
    <div class="mb-4 flex flex-wrap gap-x-6 gap-y-2 text-sm">
      <span>Period spend per merge <strong>{if @period, do: usd(@period), else: "N/A"}</strong></span>
      <span :if={@mean}>Average daily rate <strong>{usd(@mean)}</strong></span>
      <span :if={@limits != []} class="text-muted-foreground">Limits {usd(hd(@limits))} to {usd(
        List.last(@limits)
      )}</span>
    </div>
    <GearedWeb.Charts.axes x="Day" y="Spend per merge (USD)" />
    <div class="flex">
      <div class="relative w-16 shrink-0 text-xs tabular-nums">
        <span
          :for={i <- 0..4}
          class="absolute right-2 -translate-y-1/2"
          style={"top:#{@y.(@peak*i/4)}px"}
        >{usd(@peak * i / 4)}</span>
      </div>
      <div class="overflow-x-auto">
        <div class="relative flex tabular-nums" style={"min-width:#{length(@days)*78}px"}>
          <div
            :for={limit <- @limits}
            class="absolute inset-x-0 border-t border-dashed border-muted-foreground/70"
            style={"top:#{@y.(limit)}px"}
          >
          </div>
          <div
            :if={@mean}
            class="absolute inset-x-0 border-t border-sky-500"
            style={"top:#{@y.(@mean)}px"}
          >
          </div>
          <.link
            :for={{d, prev} <- @points}
            navigate={day_path(@query, d.date)}
            data-tip={d.label}
            aria-label={d.label}
            class="relative flex flex-1 flex-col items-center rounded text-xs hover:bg-muted/50 focus-visible:ring-2"
          >
            <svg
              viewBox="0 0 100 200"
              preserveAspectRatio="none"
              aria-hidden="true"
              class="h-[200px] w-full overflow-visible"
            >
              <line
                :if={d.rate && prev && prev.rate}
                x1="-50"
                x2="50"
                y1={@y.(prev.rate)}
                y2={@y.(d.rate)}
                stroke="currentColor"
                stroke-width="1.5"
                vector-effect="non-scaling-stroke"
              />
            </svg>
            <span
              :if={d.rate}
              class="absolute size-2.5 -translate-y-1/2 rounded-full bg-foreground"
              style={"top:#{@y.(d.rate)}px"}
            ></span>
            <span class="font-semibold">{if d.rate, do: usd_short(d.rate)}</span>
            <span class="mt-auto pt-2">{Calendar.strftime(d.date, "%b %-d")}</span>
            <span class="text-muted-foreground">{if d.spend, do: usd_short(d.spend), else: "N/A"} spent</span>
            <span class="text-muted-foreground">{d.merges} merged</span>
          </.link>
        </div>
      </div>
    </div>
    <p class="mt-4 text-xs text-muted-foreground">
      Each dot divides daily spend by merges. Days without merges contribute spend only to the period rate.
      The blue line averages the daily rates. Dashed lines show two standard deviations after 20 days with rates.
    </p>
    """
  end

  @bands [
    {"all", "All costs", 0, nil},
    {"low", "Under $1", 0, 1},
    {"mid", "$1 to under $10", 1, 10},
    {"high", "$10 to under $100", 10, 100},
    {"top", "$100 or more", 100, nil}
  ]

  defp costs(assigns) do
    modes =
      [{"dots", "Pull requests"}, {"spread", "Distribution"}] ++
        if(assigns.teams, do: [{"team", "By team"}], else: []) ++
        if(assigns.lead, do: [{"person", "By person"}], else: [])

    {mode, _} = List.keyfind(modes, assigns.params["cost_view"], 0, hd(modes))
    {band, _, low, high} = List.keyfind(@bands, assigns.params["cost_band"], 0, hd(@bands))

    changes =
      Enum.filter(
        assigns.data.changes,
        &(&1.cost && &1.cost >= low && (is_nil(high) or &1.cost < high))
      )

    query = if assigns.lead, do: assigns.query, else: Map.delete(assigns.query, :person)
    query = Map.merge(query, %{cost_view: mode, cost_band: band})

    assigns =
      assign(assigns,
        modes: modes,
        mode: mode,
        bands: @bands,
        band: band,
        changes: changes,
        links: query,
        missing: Enum.count(assigns.data.changes, &is_nil(&1.cost))
      )

    ~H"""
    <div class="space-y-4">
      <div class="flex flex-wrap gap-2">
        <.link
          :for={{key, label} <- @modes}
          navigate={ChartLinks.path("C4", %{@links | cost_view: key})}
          aria-current={if key == @mode, do: "true"}
          class="rounded-md border border-border px-3 py-1.5 text-sm transition hover:bg-muted aria-current:bg-foreground aria-current:text-background"
        >{label}</.link>
      </div>
      <div class="flex flex-wrap gap-x-4 gap-y-1 text-sm">
        <.link
          :for={{key, label, _, _} <- @bands}
          navigate={ChartLinks.path("C4", %{@links | cost_band: key})}
          aria-current={if key == @band, do: "true"}
          class="text-muted-foreground underline-offset-4 hover:underline aria-current:font-semibold aria-current:text-foreground aria-current:underline"
        >{label}</.link>
      </div>
      <p class="text-xs text-muted-foreground">
        Each session shares its cost across its pull requests. The cost axis uses a logarithmic scale.
        <span :if={@missing > 0}>Pull requests without prices: {@missing}.</span>
      </p>
      <%= cond do %>
        <% @changes == [] -> %>
          <p class="py-6 text-center text-sm">No priced pull requests match these filters.</p>
        <% @mode == "dots" -> %>
          <p class="text-xs text-muted-foreground">
            Each dot represents one merge. Lines connect agent averages. Hollow points have fewer than five merges.
          </p>
          <DeliveryViz.cost_dots
            id="delivery-request-costs"
            changes={@changes}
            since={@data.since}
            until={@data.until}
            bucket={@data.bucket}
          />
        <% true -> %>
          <.ridges changes={@changes} mode={@mode} query={@links} />
      <% end %>
      <.requests :if={@changes != []} changes={@changes} query={@links} params={@params} lead={@lead} />
    </div>
    """
  end

  defp page_param(value) when is_binary(value) and byte_size(value) <= 9, do: value
  defp page_param(_), do: ""

  defp requests(assigns) do
    sorted = Enum.sort_by(assigns.changes, &{-&1.cost, &1.url})
    pages = ceil(length(sorted) / 25)

    page =
      case Integer.parse(page_param(assigns.params["cost_page"])) do
        {n, ""} when n in 1..pages//1 -> n
        _ -> 1
      end

    assigns =
      assign(assigns, page: page, pages: pages, rows: Enum.slice(sorted, (page - 1) * 25, 25))

    ~H"""
    <details open={@query.cost_band != "all" or @page > 1} class="border-t border-border pt-3 text-sm">
      <summary class="cursor-pointer font-medium">{length(@changes)} matching pull requests</summary>
      <div :for={r <- @rows} class="flex flex-wrap items-center gap-3 border-b border-border py-2">
        <a
          href={r.url}
          target="_blank"
          rel="noopener"
          class="min-w-32 flex-1 truncate hover:underline"
          title={r.title}
        >{r.repo}#{r.number} {r.title}</a>
        <.link
          :if={@lead && r.person}
          navigate={ChartLinks.path("C4", Map.put(@query, :person, r.person))}
          class="text-accent-ink hover:underline"
        >{r.person}</.link>
        <span class="tabular-nums">{usd(r.cost)}</span>
      </div>
      <div :if={@pages > 1} class="flex justify-between py-2">
        <.link
          :for={{label, n} <- [{"Previous", @page - 1}, {"Next", @page + 1}]}
          :if={n in 1..@pages}
          navigate={ChartLinks.path("C4", Map.put(@query, :cost_page, n))}
          class="text-accent-ink hover:underline"
        >{label}</.link>
      </div>
    </details>
    """
  end

  defp ridges(assigns) do
    groups =
      case assigns.mode do
        "person" -> Enum.group_by(assigns.changes, & &1.person)
        "team" -> Enum.group_by(assigns.changes, & &1.team)
        _ -> %{nil => assigns.changes}
      end

    max_cost = Enum.max_by(assigns.changes, & &1.cost).cost
    decades = max(1, ceil(:math.log10(max(max_cost, 0.01))) + 2)
    x = fn cost -> (:math.log10(max(cost, 0.01)) + 2) * 100 / decades end

    rows =
      for {name, changes} <- groups do
        costs = Enum.map(changes, & &1.cost)
        median = Stats.quantile(costs, 0.5)
        dots = if length(changes) < 10, do: changes, else: []

        link =
          cond do
            is_nil(name) ->
              nil

            assigns.mode == "person" ->
              ChartLinks.path("C4", Map.merge(assigns.query, %{person: name, cost_view: "dots"}))

            true ->
              ChartLinks.path("C4", Map.merge(assigns.query, %{team: name, cost_view: "dots"}))
          end

        %{
          name: name || if(assigns.mode == "spread", do: "All merges", else: "Unassigned"),
          link: link,
          count: length(costs),
          median: median,
          dots: dots,
          path: if(dots == [], do: ridge(costs, x)),
          label:
            "#{length(costs)} merged · #{usd(Enum.min(costs))} to #{usd(Enum.max(costs))} · median #{usd(median)}"
        }
      end

    assigns =
      assign(assigns, rows: Enum.sort_by(rows, &{-&1.median, &1.name}), x: x, decades: decades)

    ~H"""
    <p class="text-xs text-muted-foreground">
      Peaks show common costs within each group. A vertical line marks the median. Groups below ten merges show individual dots.
    </p>
    <GearedWeb.Charts.axes
      x="Cost per pull request (USD, log scale)"
      y={
        case @mode do
          "person" -> "Person"
          "team" -> "Team"
          _ -> "Relative frequency"
        end
      }
    />
    <div class="max-h-[32rem] overflow-auto">
      <div class="min-w-[34rem] text-xs tabular-nums">
        <div
          :for={r <- @rows}
          class="grid grid-cols-[8rem_1fr_7rem] items-center gap-5 border-b border-border py-1 hover:bg-muted/40"
        >
          <.link
            :if={r.link}
            navigate={r.link}
            title={r.name}
            class="truncate font-medium text-accent-ink hover:underline"
          >{r.name}</.link>
          <span :if={!r.link}>{r.name}</span>
          <div class="relative h-14" tabindex="0" data-tip={"#{r.name} · #{r.label}"}>
            <svg
              :if={r.path}
              viewBox="0 0 100 50"
              preserveAspectRatio="none"
              class="h-full w-full text-sky-500"
              role="img"
              aria-label={r.label}
            >
              <path
                d={r.path}
                fill="currentColor"
                fill-opacity=".24"
                stroke="currentColor"
                vector-effect="non-scaling-stroke"
              />
            </svg>
            <span
              class="absolute bottom-0 h-5 border-l-2 border-foreground"
              style={"left:#{@x.(r.median)}%"}
            ></span>
            <a
              :for={{c, i} <- Enum.with_index(r.dots)}
              href={c.url}
              target="_blank"
              rel="noopener"
              data-tip={"#{c.repo}##{c.number} · #{usd(c.cost)}"}
              aria-label={"#{c.repo}##{c.number} · #{usd(c.cost)}"}
              class="absolute size-2.5 -translate-x-1/2 rounded-full bg-sky-500 hover:ring-2"
              style={"left:#{@x.(c.cost)}%;bottom:#{5+rem(i,4)*11}px"}
            ></a>
          </div>
          <span>{usd(r.median)} median<br />{r.count} merged</span>
        </div>
        <div class="sticky bottom-0 ml-[9.25rem] mr-[8.25rem] flex justify-between bg-card py-2">
          <span :for={n <- 0..@decades}>{usd_short(:math.pow(10, n - 2))}</span>
        </div>
      </div>
    </div>
    """
  end

  defp ridge(costs, x) do
    bins = Enum.frequencies_by(costs, &round(x.(&1) / 2))

    heights =
      for i <- 0..50 do
        Enum.sum_by(-3..3, fn j -> Map.get(bins, i + j, 0) * (4 - abs(j)) end)
      end

    peak = Enum.max(heights)

    points =
      Enum.map_join(Enum.with_index(heights), fn {h, i} -> " L#{i * 2} #{49 - 46 * h / peak}" end)

    "M0 49#{points} L100 49 Z"
  end
end
