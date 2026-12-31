defmodule GearedWeb.ComparisonCharts do
  use GearedWeb, :html

  alias Geared.Analytics
  alias Geared.Analytics.Stats
  alias GearedWeb.{ChartLinks, ChartPeople, Charts}

  def load(id, filters, params) do
    rows = ChartPeople.rows(filters)

    previous =
      with "N1" <- id,
           person when is_binary(person) <- params["focus"] || params["person"],
           true <- Enum.any?(rows, &(&1.person == person)),
           %{} = prior <- Analytics.previous_window(filters) do
        Enum.find(ChartPeople.rows(prior), &(&1.person == person))
      else
        _ -> nil
      end

    %{rows: rows, previous: previous}
  end

  def chart(assigns) do
    colors =
      assigns.data.rows
      |> Enum.frequencies_by(& &1.team)
      |> Enum.sort_by(fn {team, n} -> {-n, team} end)
      |> Enum.with_index(fn {team, _}, i ->
        {team, if(assigns.teams, do: color(i), else: color(0))}
      end)
      |> Map.new()

    assigns = assign(assigns, rows: assigns.data.rows, colors: colors)

    ~H"""
    <section
      id="comparison-chart"
      class="space-y-4 rounded-xl border border-border bg-card p-4 text-sm tabular-nums sm:p-6"
    >
      <%= cond do %>
        <% @rows == [] -> %>
          <p>No people have activity in this period.</p>
        <% @id in ["N1","1b","3"] -> %>
          <.scatter {assigns} />
        <% @id in ["N9","9"] -> %>
          <.spread {assigns} />
        <% @id == "8" -> %>
          <.area_chart {assigns} />
        <% @id == "6" -> %>
          <.profile {assigns} />
        <% true -> %>
          <.paired {assigns} />
      <% end %>
      <details :if={@rows != [] and @id in ["N1", "1b", "3", "8"]}>
        <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
          All people and exact values
        </summary>
        <div
          :for={r <- @rows}
          class="flex flex-wrap justify-between gap-2 border-b border-border py-2 text-xs"
        >
          <.link navigate={person_path(r, @query)} class="break-all hover:underline">{detail(
            r,
            @id
          )}</.link>
          <.link
            :if={@id == "N1"}
            navigate={ChartLinks.path(@id, Map.put(@query, :person, r.person))}
            class="text-accent-ink hover:underline"
          >Compare with the previous period</.link>
        </div>
      </details>
    </section>
    """
  end

  defp color(i) when i < 4, do: "var(--chart-#{i + 1})"
  defp color(_), do: "var(--muted-foreground)"
  defp person_path(r, q), do: ~p"/people/#{r.person}?#{Map.drop(q, [:person, :pick])}"
  defp divide(a, b) when b > 0, do: a / b
  defp divide(_, _), do: nil
  defp num(nil), do: "–"
  defp num(n), do: deliveries_per_hour(n)
  defp money(nil), do: "–"
  defp money(n), do: usd(n)
  defp cost(r), do: divide(r.spend, r.deliveries)
  defp output(r), do: divide(r.interactive, r.human_hours)
  defp multiplier(r), do: divide(r.agent_hours, r.human_hours)
  defp total(rows, key), do: Enum.sum_by(rows, &Map.fetch!(&1, key))
  defp peak(rows, key), do: Enum.max(Enum.map(rows, &Map.fetch!(&1, key)), fn -> 0 end)

  defp median(rows, fun),
    do: Stats.quantile(for(r <- rows, v = fun.(r), is_number(v), do: v), 0.5)

  defp tooltip(r, id) do
    values =
      cond do
        id in ["N1", "N9", "P8"] ->
          [
            "Token cost: #{usd(r.spend)}",
            "Merged pull requests: #{r.deliveries}",
            "Token cost per merge: #{money(cost(r))}"
          ]

        id in ["3", "7"] ->
          [
            "Human hours: #{num(r.human_hours)}",
            "Agent hours: #{num(r.agent_hours)}",
            "Agent hours per human hour: #{num(multiplier(r))}"
          ]

        true ->
          [
            "Human hours: #{num(r.human_hours)}",
            "Interactive merges: #{r.interactive}",
            "Merges per human hour: #{num(output(r))}"
          ]
      end

    Enum.join([r.person | values], "\n")
  end

  defp detail(r, id) do
    values =
      cond do
        id in ["N1", "N9", "P8"] ->
          "#{usd(r.spend)} · #{r.deliveries} merges · #{money(cost(r))} per merge"

        id in ["3", "7"] ->
          "#{num(r.human_hours)} human h · #{num(r.agent_hours)} agent h · #{num(multiplier(r))} agent h per human h"

        true ->
          "#{num(r.human_hours)} human h · #{r.interactive} interactive merges · #{num(output(r))} per human h"
      end

    "#{r.person} · #{values}"
  end

  defp legend(assigns) do
    entries =
      assigns.colors
      |> Enum.group_by(fn {_, color} -> color end, fn {team, _} -> team_label(team) end)
      |> Enum.map(fn
        {color, [team]} -> {color, team}
        {color, teams} -> {color, "#{length(teams)} other teams"}
      end)
      |> Enum.sort()

    assigns = assign(assigns, entries: entries)

    ~H"""
    <div :if={@teams} class="flex flex-wrap gap-x-4 gap-y-1 text-xs">
      <span :for={{c, label} <- @entries} class="flex items-center gap-1.5">
        <span class="size-2 rounded-full" style={"background:#{c}"}></span>{label}
      </span>
    </div>
    """
  end

  defp rate_guides(mx, my, sx, sy) do
    scale = :math.pow(10, :math.floor(:math.log10(my / mx)))

    guides =
      for factor <- [0.2, 0.5, 1, 2, 5, 10, 20],
          rate = factor * scale,
          height = mx * rate / my,
          height > 0.1,
          height <= 4 do
        label = :erlang.float_to_binary(rate, [:compact, decimals: 8])
        {sx.(min(mx, my / rate)), sy.(min(my, mx * rate)), label}
      end

    Enum.take(guides, 4)
  end

  defp person_labels(rows, sx, sy) do
    points = Enum.map(rows, &{sx.(&1.human_hours), sy.(&1.interactive), &1.person})

    points
    |> Enum.group_by(fn {_, y, _} -> floor(y / 22) end)
    |> Enum.map(fn {_, group} -> Enum.max(group) end)
    |> Enum.sort(:desc)
    |> Enum.reduce_while([], fn
      _, [_, _, _, _] = labels ->
        {:halt, labels}

      {x, y, person}, labels ->
        name = person |> String.split("@", parts: 2) |> hd()
        edge = x + 16 + 9 * String.length(name)

        if edge <= 740 and y <= 330 and
             not Enum.any?(labels, fn {_, ly, _} -> abs(y - ly) < 21 end) and
             not Enum.any?(points, fn {px, py, _} ->
               px > x and px <= edge and abs(y - py) < 14
             end) do
          {:cont, [{x + 10, y, name} | labels]}
        else
          {:cont, labels}
        end
    end)
  end

  defp scatter(assigns) do
    {x, y, xlabel, ylabel, rate, unit} =
      case assigns.id do
        "N1" ->
          {:spend, :deliveries, "Token cost (USD)", "Merges", &cost/1, "per merge"}

        "1b" ->
          {:human_hours, :interactive, "Human hours", "Interactive merges", &output/1,
           "merges per human hour"}

        "3" ->
          {:human_hours, :agent_hours, "Human hours", "Agent hours", &multiplier/1,
           "agent hours per human hour"}
      end

    rows = assigns.rows
    prior = assigns.data.previous
    bounds = rows ++ List.wrap(prior)
    {mx, xt} = Charts.scale(peak(bounds, x))
    {my, yt} = Charts.scale(peak(bounds, y), y != :agent_hours)
    sx = fn v -> 64 + 676 * v / mx end
    sy = fn v -> 340 - 290 * v / my end
    cost? = x == :spend

    overall =
      if cost?,
        do: divide(total(rows, x), total(rows, y)),
        else: divide(total(rows, y), total(rows, x))

    mid = median(rows, rate)
    fmt = if cost?, do: &money/1, else: &num/1

    output? = assigns.id == "1b"
    rates = if output?, do: [{overall, "9 4"}], else: [{overall, "6 3"}, {mid, "2 3"}]

    rays =
      for {v, dash} <- rates, is_number(v), v > 0 do
        slope = if cost?, do: 1 / v, else: v
        {sx.(min(mx, my / slope)), sy.(min(my, mx * slope)), dash}
      end

    selected =
      Enum.find(rows, &(&1.person == (assigns.params["focus"] || assigns.params["person"])))

    assigns =
      assign(assigns,
        x: x,
        y: y,
        xlabel: xlabel,
        ylabel: ylabel,
        xt: xt,
        yt: yt,
        sx: sx,
        sy: sy,
        overall: fmt.(overall),
        mid: fmt.(mid),
        unit: unit,
        rays: rays,
        guides: if(output?, do: rate_guides(mx, my, sx, sy), else: []),
        labels: if(output?, do: person_labels(rows, sx, sy), else: []),
        prior: prior,
        selected: selected
      )

    ~H"""
    <p>
      Across the people shown, the rate is <strong>{@overall}</strong> {@unit}. The median rate is
      <strong>{@mid}</strong> {@unit}.
    </p>
    <p class="text-xs text-muted-foreground">
      Long dashes show the overall rate.
      <%= if @id == "1b" do %>
        The dotted lines show merges per human hour in interactive sessions.
      <% else %>
        Dots show the median rate.
      <% end %>
      Each circle opens a person. <span :if={@id == "3"}>Agent sessions can overlap.</span>
    </p>
    <details :if={@id == "N1"} id="previous-period" class="text-xs">
      <summary class="cursor-pointer font-medium text-accent-ink">
        Compare with the previous period{if @selected, do: " for " <> @selected.person}
      </summary>
      <div class="mt-2 flex max-h-32 flex-wrap gap-2 overflow-auto">
        <.link :if={@selected} patch={ChartLinks.path("N1", @query)} class="p-1 underline">Clear</.link>
        <.link
          :for={r <- @rows}
          patch={ChartLinks.path("N1", Map.put(@query, :focus, r.person))}
          class="rounded border border-border p-1 hover:bg-muted"
        >{r.person}</.link>
      </div>
    </details>
    <p :if={@id == "N1" && @selected && !@prior} class="text-xs">
      No previous period data for {@selected.person}.
    </p>
    <GearedWeb.Charts.axes x={@xlabel} y={@ylabel} />
    <.legend teams={@teams} colors={@colors} />
    <div class="overflow-x-auto">
      <svg
        viewBox={if @id == "1b", do: "0 0 840 388", else: "0 0 780 388"}
        class="w-full min-w-[620px] text-xs"
        aria-label={"#{@ylabel} by #{@xlabel}"}
      >
        <text x="64" y="16" class="fill-foreground">{@ylabel}</text>
        <text x="740" y="382" text-anchor="end" class="fill-foreground">{@xlabel}</text>
        <g :for={v <- @yt}>
          <line x1="64" x2="740" y1={@sy.(v)} y2={@sy.(v)} class="stroke-border" />
          <text x="54" y={@sy.(v) + 4} text-anchor="end" class="fill-muted-foreground">
            {tick(v)}
          </text>
        </g>
        <g :for={v <- @xt}>
          <line x1={@sx.(v)} x2={@sx.(v)} y1="50" y2="340" class="stroke-border" />
          <text x={@sx.(v)} y="360" text-anchor="middle" class="fill-muted-foreground">
            {tick(v)}
          </text>
        </g>
        <g :for={{x, y, label} <- @guides} class="rate-guide">
          <line x1="64" y1="340" x2={x} y2={y} stroke-dasharray="2 4" class="stroke-muted-foreground" />
          <text x={x + 6} y={if y <= 50, do: 39, else: y + 4} class="fill-muted-foreground">
            {label} / h
          </text>
        </g>
        <line
          :for={{x, y, dash} <- @rays}
          x1="64"
          y1="340"
          x2={x}
          y2={y}
          stroke-dasharray={dash}
          class={if @id == "1b", do: "stroke-foreground", else: "stroke-muted-foreground"}
        />
        <g :if={@prior}>
          <defs>
            <marker
              id="cost-arrow"
              orient="auto"
              markerWidth="6"
              markerHeight="6"
              refX="6"
              refY="3"
            >
              <path d="M0 0 L6 3 L0 6Z" class="fill-foreground" />
            </marker>
          </defs>
          <line
            x1={@sx.(@prior.spend)}
            y1={@sy.(@prior.deliveries)}
            x2={@sx.(@selected.spend)}
            y2={@sy.(@selected.deliveries)}
            marker-end="url(#cost-arrow)"
            class="stroke-foreground"
            stroke-width="2"
          />
        </g>
        <a
          :for={r <- @rows}
          href={person_path(r, @query)}
          aria-label={detail(r, @id)}
          class="group"
        >
          <title>{tooltip(r, @id)}{if @teams, do: "\nTeam: #{team_label(r.team)}"}</title>
          <circle
            cx={@sx.(Map.fetch!(r, @x))}
            cy={@sy.(Map.fetch!(r, @y))}
            r={if r == @selected, do: 7, else: 5}
            fill={@colors[r.team]}
            class={[
              "opacity-85 group-hover:stroke-foreground group-focus:stroke-foreground",
              if(r == @selected, do: "stroke-foreground", else: "stroke-card")
            ]}
          />
        </a>
        <text
          :for={{x, y, name} <- @labels}
          x={x}
          y={y + 4}
          class="pointer-events-none fill-foreground stroke-card font-medium"
          stroke-width="4"
          paint-order="stroke"
          aria-hidden="true"
        >
          {name}
        </text>
      </svg>
    </div>
    <p :if={@prior} class="text-xs">
      The arrow starts in the previous period. {detail(@prior, @id)}
    </p>
    <.missing
      :if={@id == "N1"}
      rows={Enum.filter(@rows, &(&1.deliveries == 0 and &1.spend > 0))}
      id={@id}
      query={@query}
    />
    """
  end

  defp tick(v) when v == round(v), do: grouped(v)
  defp tick(v), do: Float.round(v * 1.0, 5)

  defp missing(assigns) do
    ~H"""
    <div :if={@rows != []} class="space-y-1 text-xs">
      <p class="font-medium">
        {if @id in ["N1", "N9"], do: "Token cost without merges", else: "No recorded human hours"}
      </p>
      <.link
        :for={r <- @rows}
        navigate={person_path(r, @query)}
        class="block break-words text-muted-foreground hover:underline"
      >{detail(r, @id)}</.link>
    </div>
    """
  end

  defp spread(assigns) do
    cost? = assigns.id == "N9"
    rate = if cost?, do: &cost/1, else: &output/1
    fmt = if cost?, do: &money/1, else: &num/1
    missing = Enum.reject(assigns.rows, &is_number(rate.(&1)))

    groups =
      assigns.rows
      |> Enum.group_by(fn r -> if assigns.teams, do: team_label(r.team), else: "Everyone" end)
      |> Enum.sort()
      |> Enum.map(fn {name, members} ->
        ref =
          if cost?,
            do: divide(total(members, :spend), total(members, :deliveries)),
            else: median(members, rate)

        {name, Enum.filter(members, &is_number(rate.(&1))), ref}
      end)
      |> Enum.reject(fn {_, _, ref} -> is_nil(ref) end)

    values = Enum.flat_map(groups, fn {_, rs, ref} -> [ref | Enum.map(rs, rate)] end)
    {limit, ticks} = Charts.scale(Enum.max([0 | values]))
    sx = fn v -> 20 + 580 * v / limit end

    groups =
      Enum.map(groups, fn {name, rs, ref} ->
        {dots, _} =
          rs
          |> Enum.sort_by(rate)
          |> Enum.map_reduce(:gb_sets.empty(), fn r, lanes ->
            x = sx.(rate.(r))

            {lane, lanes} =
              if :gb_sets.is_empty(lanes) or elem(:gb_sets.smallest(lanes), 0) > x - 11 do
                {:gb_sets.size(lanes), lanes}
              else
                {{_, lane}, rest} = :gb_sets.take_smallest(lanes)
                {lane, rest}
              end

            {{r, x, lane * 11}, :gb_sets.add({x, lane}, lanes)}
          end)

        height = 36 + Enum.max(for {_, _, offset} <- dots, do: offset)
        %{name: name, dots: dots, height: height, ref: fmt.(ref), x: sx.(ref)}
      end)

    assigns =
      assign(assigns,
        groups: groups,
        missing: missing,
        cost: cost?,
        ticks: Enum.map(ticks, &{sx.(&1), fmt.(&1)})
      )

    ~H"""
    <p>
      {if @cost,
        do: "Token cost per merge. The line shows all group token cost divided by all group merges.",
        else: "Interactive merges per human hour. The line shows the group median."} Each dot opens a person.
    </p>
    <GearedWeb.Charts.axes
      x={if @cost, do: "Token cost per merge (USD)", else: "Interactive merges per human hour"}
      y={if @teams, do: "Team", else: "People"}
    />
    <div :if={@groups != []} class="overflow-x-auto">
      <div class="min-w-[610px]">
        <div :for={g <- @groups} class="border-b border-border py-2">
          <p class="flex justify-between gap-2 text-xs">
            <strong>{g.name} ({length(g.dots)})</strong>{g.ref}
          </p>
          <svg viewBox={"0 0 620 #{g.height}"} class="w-full" aria-label={g.name}>
            <line
              :for={{x, _} <- @ticks}
              x1={x}
              x2={x}
              y1="0"
              y2={g.height}
              class="stroke-border"
            />
            <line
              x1={g.x}
              x2={g.x}
              y1="2"
              y2={g.height - 2}
              class="stroke-foreground"
              stroke-width="2"
            />
            <a
              :for={{r, x, offset} <- g.dots}
              class="group"
              href={person_path(r, @query)}
              aria-label={detail(r, @id)}
            >
              <title>{tooltip(r, @id)}</title>
              <circle
                cx={x}
                cy={18 + offset}
                r="5"
                fill={@colors[r.team]}
                class="stroke-card group-hover:stroke-foreground group-focus:stroke-foreground"
              />
            </a>
          </svg>
        </div>
        <svg viewBox="0 0 620 24" class="w-full overflow-visible">
          <text
            :for={{x, label} <- @ticks}
            x={x}
            y="16"
            text-anchor={if x == 20, do: "start", else: if(x == 600, do: "end", else: "middle")}
            class="fill-muted-foreground text-xs"
          >
            {label}
          </text>
        </svg>
      </div>
    </div>
    <.missing
      rows={if @cost, do: Enum.filter(@missing, &(&1.spend > 0)), else: @missing}
      id={@id}
      query={@query}
    />
    """
  end

  defp area_chart(assigns) do
    {rows, missing} = Enum.split_with(assigns.rows, &(&1.human_hours > 0))
    hours = total(rows, :human_hours)
    {limit, ticks} = Charts.scale(Enum.max(Enum.map(rows, &output/1), fn -> 0 end))

    {bars, _} =
      rows
      |> Enum.sort_by(&output/1, :desc)
      |> Enum.map_reduce(0, fn r, x ->
        w = 680 * r.human_hours / hours
        {{r, x + 56, w, 280 * output(r) / limit}, x + w}
      end)

    assigns =
      assign(assigns, bars: bars, missing: missing, hours: hours, limit: limit, ticks: ticks)

    ~H"""
    <p>
      Width shows each person’s share of {num(@hours)} human hours. Height shows interactive merges per human hour. Area shows interactive merges.
    </p>
    <.legend teams={@teams} colors={@colors} />
    <GearedWeb.Charts.axes x="Share of human hours (%)" y="Interactive merges per human hour" />
    <div :if={@bars != []} class="overflow-x-auto">
      <svg
        viewBox="0 0 750 350"
        class="w-full min-w-[590px] text-xs"
        aria-label="Interactive merges by share of human time"
      >
        <g :for={v <- @ticks}>
          <line
            x1="56"
            x2="736"
            y1={315 - 280 * v / @limit}
            y2={315 - 280 * v / @limit}
            class="stroke-border"
          />
          <text x="48" y={319 - 280 * v / @limit} text-anchor="end" class="fill-muted-foreground">
            {tick(v)}
          </text>
        </g>
        <a
          :for={{r, x, w, h} <- @bars}
          href={person_path(r, @query)}
          aria-label={detail(r, @id)}
          class="group"
        >
          <title>{tooltip(r, @id)}</title>
          <rect
            x={x}
            y={315 - h}
            width={w}
            height={h}
            fill={@colors[r.team]}
            class="opacity-80 group-hover:opacity-100 group-focus:opacity-100"
          />
          <line x1={x} x2={x} y1={315 - h} y2="315" class="stroke-card" />
          <rect x={x} y="320" width={w} height="6" fill={@colors[r.team]} />
          <rect
            x={x}
            y="35"
            width={w}
            height="291"
            fill="transparent"
            class="group-hover:stroke-foreground group-focus:stroke-foreground"
          />
        </a>
        <text
          :for={i <- 0..4}
          x={56 + 170 * i}
          y="344"
          text-anchor="middle"
          class="fill-muted-foreground"
        >
          {25 * i}%
        </text>
      </svg>
    </div>
    <.missing rows={@missing} id={@id} query={@query} />
    """
  end

  defp paired(assigns) do
    rows = assigns.rows
    cost? = assigns.id == "P8"

    rows =
      if cost?,
        do: Enum.sort_by(rows, &cost/1),
        else: Enum.sort_by(rows, &{is_number(multiplier(&1)), multiplier(&1)}, :desc)

    max_hours = max(peak(rows, :human_hours), peak(rows, :agent_hours))

    assigns =
      assign(assigns,
        rows: rows,
        cost: cost?,
        hours: max_hours,
        spend: peak(rows, :spend),
        merges: peak(rows, :deliveries)
      )

    ~H"""
    <GearedWeb.Charts.axes
      x={if @cost, do: "Token cost (USD) to the left, merges to the right", else: "Hours"}
      y="Person"
    />
    <p :if={@cost}>Token cost and merges use separate scales. People with no merges appear last.</p>
    <p :if={!@cost}>
      The solid dot shows human hours. The open dot shows agent hours. Agent sessions can overlap.
    </p>
    <div class="overflow-x-auto">
      <div class="min-w-[560px] text-xs">
        <div
          :if={@cost}
          class="grid grid-cols-[1fr_9rem_1fr_7rem] gap-3 pb-2 text-muted-foreground"
        >
          <span>Token cost to {usd(@spend)}</span><span class="text-center">Person</span><span class="text-right">Merges to {@merges}</span><span class="text-right">Per merge</span>
        </div>
        <div :if={!@cost} class="grid grid-cols-[9rem_1fr_6rem] gap-4 pb-2 text-muted-foreground">
          <span>Person</span><span class="flex justify-between"><span>0 h</span>{num(@hours)} h</span><span class="text-right">Agent / human</span>
        </div>
        <.link
          :for={r <- @rows}
          navigate={person_path(r, @query)}
          data-tip={tooltip(r, @id)}
          aria-label={detail(r, @id)}
          class="group block border-t border-border py-2 transition-colors hover:bg-muted focus:bg-muted"
        >
          <%= if @cost do %>
            <div class="grid grid-cols-[1fr_9rem_1fr_7rem] items-center gap-3">
              <div class="grid grid-cols-[5rem_1fr] items-center gap-2">
                {usd(r.spend)}
                <div class="flex flex-1 justify-end">
                  <div
                    class="h-3 rounded-l-sm bg-chart-1"
                    style={"width:#{share(r.spend,@spend)}%"}
                  >
                  </div>
                </div>
              </div>
              <span class="truncate text-center">{r.person}</span>
              <div class="grid grid-cols-[1fr_3rem] items-center gap-2">
                <div><div class="h-3 rounded-r-sm bg-chart-2" style={"width:#{share(r.deliveries,@merges)}%"}></div></div>{r.deliveries}
              </div>
              <span class="text-right">{money(cost(r))}</span>
            </div>
          <% else %>
            <% human = share(r.human_hours, @hours) %>
            <% agent = share(r.agent_hours, @hours) %>
            <div class="grid grid-cols-[9rem_1fr_6rem] items-center gap-4">
              <span class="truncate">{r.person}</span>
              <div class="relative h-0.5 bg-muted">
                <div
                  class="absolute h-full bg-chart-2"
                  style={"left:#{min(human,agent)}%;width:#{abs(agent-human)}%"}
                >
                </div>
                <div
                  class="absolute top-1/2 size-3 -translate-x-1/2 -translate-y-1/2 rounded-full border-2 border-chart-2 bg-card"
                  style={"left:#{agent}%"}
                >
                </div>
                <div
                  class="absolute top-1/2 size-1.5 -translate-x-1/2 -translate-y-1/2 rounded-full bg-chart-2"
                  style={"left:#{human}%"}
                >
                </div>
              </div>
              <span class="text-right">{ratio(r.agent_hours, r.human_hours)}</span>
            </div>
          <% end %>
        </.link>
      </div>
    </div>
    """
  end

  defp profile(assigns) do
    rows = assigns.rows
    people = Map.new(rows, &{&1.person, &1})

    picks =
      case assigns.params["pick"] do
        s when is_binary(s) -> String.split(s, ",", trim: true)
        list when is_list(list) -> list
        _ -> []
      end

    picks = picks |> Enum.filter(&Map.has_key?(people, &1)) |> Enum.uniq() |> Enum.take(5)

    picked =
      (picks ++ [assigns.params["person"]] ++ Enum.map(rows, & &1.person))
      |> Enum.filter(&Map.has_key?(people, &1))
      |> Enum.uniq()
      |> Enum.take(max(2, length(picks)))

    selected = Enum.map(picked, &Map.fetch!(people, &1))

    metrics = [
      {:human_hours, "Human hours", &num/1},
      {:agent_hours, "Agent hours", &num/1},
      {:spend, "Token cost", &usd/1},
      {:deliveries, "Merges", &int/1}
    ]

    axes =
      Enum.with_index(metrics, fn {key, label, fmt}, i ->
        %{key: key, label: label, fmt: fmt, limit: peak(selected, key), y: 28 + i * 72}
      end)

    lines =
      Enum.with_index(selected, fn r, i ->
        points =
          for a <- axes do
            v = Map.fetch!(r, a.key)
            {154 + 500 * (divide(v, a.limit) || 0), a.y, a.fmt.(v)}
          end

        %{
          r: r,
          c: color(i),
          points: points,
          path: Enum.map_join(points, " ", fn {x, y, _} -> "#{x},#{y}" end)
        }
      end)

    assigns = assign(assigns, lines: lines, axes: axes, picked: picked)

    ~H"""
    <p>
      Select two to five people. Each line follows one person. Each scale starts at zero and ends at the largest selected value.
    </p>
    <GearedWeb.Charts.axes x="Value on each row’s scale" y="Measure" />
    <details id="comparison-selection" class="rounded-lg border border-border p-3">
      <summary class="cursor-pointer">Change the selection ({length(@picked)} of 5)</summary>
      <div class="mt-2 flex max-h-52 flex-wrap gap-2 overflow-y-auto">
        <%= for r <- @rows do %>
          <% active = r.person in @picked %>
          <% next = if active, do: List.delete(@picked, r.person), else: @picked ++ [r.person] %>
          <.link
            :if={length(next) in 2..5}
            navigate={ChartLinks.path("6", Map.put(@query, :pick, Enum.join(next, ",")))}
            class="rounded border border-border px-2 py-1 text-xs hover:bg-muted"
          >
            {if active, do: "Remove", else: "Add"} {r.person}
          </.link>
          <span :if={length(next) not in 2..5} class="px-2 py-1 text-xs text-muted-foreground">{if active,
            do: "Selected"} {r.person}</span>
        <% end %>
      </div>
    </details>
    <div class="overflow-x-auto">
      <svg
        viewBox="0 0 740 276"
        class="min-w-[620px] w-full text-xs"
        aria-label="Selected people across four measures"
      >
        <g :for={a <- @axes}>
          <text x="0" y={a.y + 4} class="fill-foreground">{a.label}</text>
          <line x1="154" x2="654" y1={a.y} y2={a.y} class="stroke-border" stroke-width="2" />
          <text x="143" y={a.y + 4} text-anchor="end" class="fill-muted-foreground">0</text>
          <text x="666" y={a.y + 4} class="fill-muted-foreground">{a.fmt.(a.limit)}</text>
        </g>
        <a
          :for={line <- @lines}
          href={person_path(line.r, @query)}
          class="group"
          aria-label={line.r.person}
        >
          <title>
            {line.r.person} · {usd(line.r.spend)} · {line.r.deliveries} merges · {num(
              line.r.human_hours
            )} human hours · {num(line.r.agent_hours)} agent hours
          </title>
          <polyline
            points={line.path}
            fill="none"
            stroke={line.c}
            stroke-width="2"
            class="group-hover:stroke-[4] group-focus:stroke-[4]"
          />
          <g :for={{x, y, label} <- line.points}>
            <circle cx={x} cy={y} r="5" fill={line.c} class="stroke-card">
              <title>{line.r.person} · {label}</title>
            </circle>
          </g>
        </a>
      </svg>
      <table class="w-full min-w-[560px] text-right text-xs">
        <thead>
          <tr>
            <th class="text-left">Person</th><th :for={a <- @axes}>{a.label}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={line <- @lines} class="border-t border-border">
            <td class="py-2 text-left">
              <.link navigate={person_path(line.r, @query)} class="hover:underline"><span
                class="mr-2 inline-block size-2 rounded-full"
                style={"background:#{line.c}"}
              ></span>{line.r.person}</.link>
            </td>
            <td :for={{_, _, v} <- line.points}>{v}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end
end
