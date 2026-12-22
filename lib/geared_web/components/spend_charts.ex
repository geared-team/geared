defmodule GearedWeb.SpendCharts do
  use GearedWeb, :html

  alias Geared.Analytics
  alias Geared.Analytics.{Alerts, Allocation, Burn, Delivery, Overview}
  alias GearedWeb.{ChartLinks, CostViz, Freshness}

  @splits [{"person", "Person"}, {"team", "Team"}, {"model", "Model"}, {"repo", "Repository"}]
  @limit 160

  def load("P10", filters, _params) do
    now = DateTime.utc_now()
    scope = Map.put(filters, :agent, nil)
    burn = Burn.burn(scope, now)
    events = Freshness.events(now, scope)
    silent = for s <- Alerts.sources(scope, now), s.silent, do: s.last
    stopped = Freshness.stopped(events, now)
    gap = is_nil(events.at) or events.late or not is_nil(stopped) or silent != []

    cutoff =
      if gap and events.at do
        [local] = Analytics.local_times([Enum.min([events.at | silent], DateTime)])
        NaiveDateTime.to_date(local)
      else
        burn.today
      end

    burn = %{
      burn
      | budget: if(!scope[:person], do: burn.budget),
        forecast: if(!gap, do: burn.forecast)
    }

    %{burn: burn, gap: gap, complete: events.at && Date.add(cutoff, -1)}
  end

  def load(id, filters, params) when id in ["N5", "P3"] do
    split =
      case params["split"] do
        "team" -> if Geared.Accounts.teams?(), do: "team", else: "person"
        key when key in ["model", "repo"] -> key
        _ -> "person"
      end

    total = Overview.total_spend(filters)
    allocation = Allocation.split(costs(split, filters), total, &elem(&1, 0), &elem(&1, 1))

    merges =
      if id == "N5" and split in ["person", "team"] and total > 0 do
        key = if split == "team", do: :team, else: :person
        Enum.frequencies_by(Overview.delivery_rows(filters), &Map.fetch!(&1, key))
      end

    rows =
      for {key, cost} <- [{nil, allocation.unassigned} | allocation.rows],
          is_number(cost) and cost > 0 do
        count = merges && key && merges[key]
        %{key: key, name: key || "Unassigned", cost: cost, rate: count && cost / count}
      end
      |> Enum.sort_by(&{-&1.cost, &1.name})

    {ranked, _} =
      Enum.map_reduce(rows, 0, fn row, sum ->
        {Map.put(row, :running, sum + row.cost), sum + row.cost}
      end)

    {shown, rest} = Enum.split(ranked, @limit)

    remaining = Enum.sum_by(rest, & &1.cost)

    marks =
      if id == "N5" do
        tiles =
          if rest == [] do
            shown
          else
            shown ++
              [
                %{
                  key: nil,
                  name: "Other (#{length(rest)})",
                  cost: remaining,
                  rate: nil
                }
              ]
          end

        layout(tiles, 0, 0, 100, 100)
      else
        shown
      end

    %{
      split: split,
      total: total,
      marks: marks,
      count: length(rows),
      remaining: remaining,
      unassigned: allocation.unassigned,
      shade: not is_nil(merges),
      max_rate: Enum.max([0 | for(r <- marks, r.rate, do: r.rate)]),
      half: threshold(ranked, total * 0.5),
      eighty: threshold(ranked, total * 0.8)
    }
  end

  defp costs("person", filters), do: Overview.spend_by_person(filters)
  defp costs("team", filters), do: Analytics.cost_by_team(filters)

  defp costs("repo", filters),
    do: for(r <- Delivery.cost_split(filters, "repo").allocation.rows, do: {r.name, r.cost})

  defp costs("model", filters) do
    Analytics.models(filters)
    |> Enum.group_by(& &1.model)
    |> Enum.map(fn {model, rows} -> {model, Enum.sum_by(rows, &(&1.cost || 0))} end)
  end

  defp threshold(rows, amount),
    do: (Enum.find_index(rows, &(&1.running >= amount)) || 0) + 1

  defp layout([], _, _, _, _), do: []

  defp layout([row], x, y, w, h),
    do: [Map.put(row, :box, "left:#{x}%;top:#{y}%;width:#{w}%;height:#{h}%")]

  defp layout(rows, x, y, w, h) do
    total = Enum.sum_by(rows, & &1.cost)
    running = Enum.scan(Enum.map(rows, & &1.cost), &+/2)

    {cost, n} =
      running
      |> Enum.drop(-1)
      |> Enum.with_index(1)
      |> Enum.min_by(fn {sum, _} -> abs(sum - total / 2) end)

    {a, b} = Enum.split(rows, n)

    if w * 2 >= h do
      width = w * (cost / total)
      layout(a, x, y, width, h) ++ layout(b, x + width, y, w - width, h)
    else
      height = h * (cost / total)
      layout(a, x, y, w, height) ++ layout(b, x, y + height, w, h - height)
    end
  end

  def chart(%{id: "P10"} = assigns) do
    scope =
      case assigns.filters do
        %{person: person} when is_binary(person) -> person
        %{teams: :all} -> "Organization"
        %{teams: teams} -> "Teams: " <> Enum.join(teams, ", ")
      end

    query = assigns.query |> Map.drop([:from, :to, :agent]) |> Map.put(:range, "this-month")
    assigns = assign(assigns, burn: assigns.data.burn, scope: scope, actual: query)

    ~H"""
    <section class="space-y-4 text-sm">
      <p class="text-muted-foreground">
        {@scope} · All agents · {Calendar.strftime(@burn.today, "%B %Y")}
      </p>
      <div class="flex flex-wrap gap-x-8 gap-y-3 tabular-nums">
        <div>Recorded spend<strong class="block text-xl">{usd(@burn.spent)}</strong></div>
        <div :if={@burn.forecast}>
          Forecast for {Calendar.strftime(@burn.last_day, "%b %-d")}
          <strong class="block text-xl">{usd(@burn.forecast.end)}</strong>
          <span class="text-muted-foreground">80% interval from {usd(@burn.forecast.low)} to {usd(
            @burn.forecast.high
          )}</span>
        </div>
        <div>
          Monthly budget<strong class="block text-xl">{if @burn.budget,
            do: usd(@burn.budget),
            else: "Unavailable"}</strong>
        </div>
      </div>
      <p :if={@data.gap} class="rounded-md bg-warning/10 p-3">
        Collection may be incomplete. Recorded spend can be too low. The forecast is unavailable.
      </p>
      <p :if={!@data.gap && !@burn.forecast}>
        The forecast needs {Burn.min_weeks()} full weeks of history. This view has {@burn.history_days} days.
      </p>
      <CostViz.burnup id="monthly-outlook" burn={@burn} />
      <p class="text-muted-foreground">
        <span :if={@burn.forecast}>Geared made the forecast on {@burn.today} from the previous {@burn.forecast.weeks} weeks.</span>
        <span :if={@data.complete}>Last complete day: {@data.complete}.</span>
        <span :if={!@data.complete}>No complete day is available.</span>
      </p>
      <.link
        :if={@lead}
        navigate={ChartLinks.path("N5", @actual)}
        class="underline underline-offset-4"
      >Inspect spending this month</.link>
      <.link :if={!@lead} navigate={~p"/spend?#{@actual}"} class="underline underline-offset-4">View spending this month</.link>
    </section>
    """
  end

  def chart(assigns) do
    assigns = assign(assigns, :splits, @splits)

    ~H"""
    <section class="space-y-4 text-sm">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <strong class="text-xl tabular-nums">{usd(@data.total)} total</strong>
        <nav aria-label="Split spend by" class="flex flex-wrap gap-1 rounded-lg bg-muted p-1">
          <.link
            :for={{key, label} <- @splits}
            :if={key != "team" || @teams}
            id={"spend-split-#{key}"}
            patch={ChartLinks.path(@id, Map.put(@query, :split, key))}
            aria-current={if key == @data.split, do: "page"}
            class={[
              "rounded-md px-3 py-1.5 transition-colors hover:text-foreground",
              if(key == @data.split,
                do: "bg-card font-medium shadow-sm",
                else: "text-muted-foreground"
              )
            ]}
          >
            {label}
          </.link>
        </nav>
      </div>
      <p :if={@data.unassigned > 0} class="text-muted-foreground">
        The total includes {usd(@data.unassigned)} of unassigned spend.
      </p>
      <%= cond do %>
        <% @data.marks == [] -> %>
          <p class="py-12 text-center text-muted-foreground">No priced spend in this range.</p>
        <% @id == "N5" -> %>
          <p class="pb-12">
            Area shows spend.
            <span :if={@data.shade}>Darker purple means higher spend per merge. Gray means no attributed rate.</span>
          </p>
          <div class="relative h-[26rem] sm:aspect-[2/1] sm:h-auto">
            <div :for={row <- @data.marks} class="group">
              <.link
                navigate={drill(row, @data.split, @query)}
                aria-label={detail(row, @data.total)}
                title={detail(row, @data.total)}
                class={[
                  "absolute overflow-hidden rounded-lg border-2 border-card transition hover:brightness-95 focus-visible:z-10 focus-visible:outline-2",
                  shade(row.rate, @data)
                ]}
                style={row.box}
              >
                <span class="block truncate px-2 pt-2 font-medium">{row.name}</span>
                <span class="block truncate px-2 tabular-nums">{usd(row.cost)}</span>
                <span :if={row.rate} class="block truncate px-2 text-xs">{usd(row.rate)} per merge</span>
              </.link>
              <span class="pointer-events-none absolute inset-x-0 -top-11 hidden truncate rounded-md bg-muted px-3 py-2 text-center tabular-nums group-hover:block group-focus-within:block">
                {detail(row, @data.total)}
              </span>
            </div>
          </div>
        <% true -> %>
          <p>
            Groups needed to reach 50% of spend: <strong>{@data.half} of {@data.count}</strong>. For 80%: <strong>{@data.eighty} of {@data.count}</strong>.
          </p>
          <div class="relative pt-12">
            <div class="overflow-x-auto">
              <div
                class="flex h-72 items-end border-b border-border"
                style={"min-width:#{length(@data.marks) * 8}px"}
              >
                <.link
                  :for={{row, rank} <- Enum.with_index(@data.marks, 1)}
                  navigate={drill(row, @data.split, @query)}
                  title={detail(row, @data.total)}
                  aria-label={detail(row, @data.total)}
                  class={[
                    "group flex h-full flex-1 items-end justify-center hover:bg-muted focus-visible:bg-muted",
                    rank in [@data.half, @data.eighty] && "border-r border-dashed border-foreground"
                  ]}
                >
                  <span class="pointer-events-none absolute inset-x-0 top-0 hidden truncate rounded-md bg-muted px-3 py-2 text-center tabular-nums group-hover:block group-focus-visible:block">
                    {detail(row, @data.total)}
                  </span>
                  <span
                    class={[
                      "mx-px w-full max-w-24 rounded-t-sm",
                      if(rank <= @data.eighty, do: "bg-chart-1", else: "bg-muted-foreground/50")
                    ]}
                    style={"height:#{100 * row.cost / hd(@data.marks).cost}%"}
                  />
                </.link>
              </div>
            </div>
          </div>
          <p class="text-muted-foreground">
            Bars show spend from {usd(hd(@data.marks).cost)} down. Dashed lines mark the 50% and 80% thresholds.
          </p>
          <p :if={@data.remaining > 0}>
            The chart shows the first {length(@data.marks)} groups. The remaining groups account for {usd(
              @data.remaining
            )}.
          </p>
      <% end %>
      <details :if={@data.marks != []}>
        <summary class="cursor-pointer font-medium">Spend and share by group</summary>
        <div class="mt-2 max-h-80 overflow-auto">
          <.link
            :for={row <- @data.marks}
            navigate={drill(row, @data.split, @query)}
            class="block break-words border-t border-border py-2 tabular-nums hover:underline"
          >
            {detail(row, @data.total)}
          </.link>
        </div>
      </details>
    </section>
    """
  end

  defp detail(row, total) do
    suffix =
      cond do
        row.rate -> " · #{usd(row.rate)} per merge"
        row[:running] && !row[:box] -> " · #{share_label(row.running, total)} cumulative"
        true -> ""
      end

    "#{row.name} · #{usd(row.cost)} · #{share_label(row.cost, total)}#{suffix}"
  end

  defp shade(_, %{shade: false}), do: "bg-chart-1/25 text-foreground"
  defp shade(nil, _), do: "bg-muted text-muted-foreground"

  defp shade(rate, data) do
    case :math.sqrt(rate / data.max_rate) do
      n when n > 0.8 -> "bg-violet-800 text-white"
      n when n > 0.6 -> "bg-violet-600 text-white"
      n when n > 0.4 -> "bg-violet-300 text-violet-950"
      n when n > 0.2 -> "bg-violet-200 text-violet-950"
      _ -> "bg-violet-100 text-violet-950"
    end
  end

  defp drill(%{key: nil}, split, query), do: ~p"/spend?#{Map.put(query, :split, split)}"

  defp drill(row, split, query) do
    key =
      Map.fetch!(
        %{"person" => :person, "team" => :team, "model" => :model, "repo" => :repo},
        split
      )

    ~p"/sessions?#{Map.put(query, key, row.key)}"
  end
end
