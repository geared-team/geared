defmodule GearedWeb.PeopleSections do
  @moduledoc """
  The per-person sections of the adoption page and the person page: the
  table of the numbers of each person, the points of the person map of the
  home page, the weekly trend of one person and their agent profile.
  """

  use GearedWeb, :html

  alias GearedWeb.{Metrics, PeopleViz}

  # {sort key, metric of `GearedWeb.Metrics`, row field}
  # The totals come first, so their bars show without a scroll.
  @columns [
    {"deliveries", :deliveries, :deliveries},
    {"hours", :human_hours, :human_hours},
    {"spend", :spend, :spend},
    {"sessions", :sessions, :sessions},
    {"leverage", :leverage, :ratio},
    {"cost", :cost_per_change, :spend_per_delivery},
    {"slip", :escape_rate, :escape},
    {"size", :median_size, :median_size}
  ]

  @doc "The first direction of a sort key: names from A to Z, numbers from the largest."
  def default_dir("person"), do: "asc"
  def default_dir(_key), do: "desc"

  @doc """
  The rows of `Geared.Analytics.People.numbers/1` sorted by `key` in `dir`
  (`"asc"` or `"desc"`). For a ratio column, a row with a low confidence
  value (`GearedWeb.Metrics.low_confidence/2`) sorts after the other rows,
  so a ratio from 2 deliveries does not lead the table. A row without a
  value sorts last in both directions, and the row without a person is
  always last.
  """
  def sort(rows, key, dir) do
    {metric, field} = if key == "person", do: {nil, :person}, else: column(key)
    {known, unknown} = Enum.split_with(rows, &(&1.person != nil))
    {valued, empty} = Enum.split_with(known, &(Map.fetch!(&1, field) != nil))

    {low, stable} =
      Enum.split_with(valued, &(metric != nil and Metrics.low_confidence(metric, &1) != nil))

    order = if dir == "asc", do: :asc, else: :desc

    Enum.sort_by(stable, &Map.fetch!(&1, field), order) ++
      Enum.sort_by(low, &Map.fetch!(&1, field), order) ++
      Enum.sort_by(empty, & &1.person) ++ unknown
  end

  defp column(key) do
    {_, metric, field} = List.keyfind(@columns, key, 0)
    {metric, field}
  end

  attr :rows, :list, required: true
  attr :teams, :map, default: nil, doc: "person => team, nil without teams"
  attr :sort, :string, required: true
  attr :dir, :string, required: true
  attr :href, :any, required: true, doc: "sort key and direction => the URL of the page"
  attr :range_query, :map, default: %{}, doc: "the window of the page, for the person links"

  attr :stages, :map,
    default: nil,
    doc: "lower case person => the stage of `Geared.Analytics.People.adoption/2`, or nil"

  attr :max, :map,
    default: nil,
    doc: "sort key => the largest value of the column, for a small bar in its cells, or nil"

  def numbers_table(assigns) do
    {deliveries, hours} = Geared.Analytics.People.min_sample()
    assigns = assign(assigns, columns: @columns, min_deliveries: deliveries, min_hours: hours)

    ~H"""
    <div class="overflow-x-auto">
      <table id="person-numbers-table" class="w-full text-sm">
        <thead>
          <tr>
            <.th>
              <.sort_link key="person" label="Person" sort={@sort} dir={@dir} href={@href} />
            </.th>
            <.th :if={@teams}>Team</.th>
            <.th :if={@stages}>Stage</.th>
            <.th :for={{key, metric, _} <- @columns} numeric>
              <span title={Metrics.label(metric)}>
                <.sort_link
                  key={key}
                  label={Metrics.name(metric)}
                  sort={@sort}
                  dir={@dir}
                  href={@href}
                />
              </span>
            </.th>
          </tr>
        </thead>
        <tbody>
          <tr
            :for={row <- @rows}
            id={"person-numbers-#{row.person || "none"}"}
            class="border-t border-border align-top"
          >
            <td class="py-2.5 pr-4">
              <.link
                :if={row.person}
                navigate={~p"/people/#{row.person}?#{@range_query}"}
                class="hover:text-accent-ink"
              >
                {row.person}
              </.link>
              <span :if={!row.person} class="text-muted-foreground">No person in the data</span>
            </td>
            <td :if={@teams} class="py-2.5 pr-4">{@teams[row.person] || "–"}</td>
            <td :if={@stages} class="py-2.5 pr-4 text-xs">
              <span
                :if={stage = row.person && @stages[String.downcase(row.person)]}
                id={"stage-#{row.person}"}
                class="flex items-center gap-2 whitespace-nowrap"
              >
                <PeopleViz.sparkline id={"spark-#{row.person}"} weeks={stage.weekly} />
                {Geared.Analytics.Stages.label(stage.stage)}
              </span>
            </td>
            <td
              :for={{key, metric, field} <- @columns}
              class="py-2.5 pr-4 text-right tabular-nums last:pr-0"
            >
              <.cell row={row} key={key} metric={metric} field={field} max={@max && @max[key]} />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <p class="mt-3 text-xs text-muted-foreground">
      {Metrics.label(:leverage)}. {Metrics.label(:cost_per_change)}. {Metrics.label(:escape_rate)}. {Metrics.label(
        :median_size
      )}. Direct pushes have no line counts, so the median does not include them. The definitions are the same as for the team. A person row adds up to the team for deliveries, human hours and spend. A ratio of the team is not the mean of the ratios of its people. Low confidence: fewer than {@min_deliveries} deliveries, or for changes per human hour also fewer than {@min_hours} human hours. Such a ratio has an error of about a third or more. For Median size, the label marks a median from fewer than {@min_deliveries} pull requests with line counts. The arrows show the change from the previous period of the same length, and only when the data covers that period. A change is within noise when either period is low confidence.
    </p>
    """
  end

  attr :key, :string, required: true
  attr :label, :string, required: true
  attr :sort, :string, required: true
  attr :dir, :string, required: true
  attr :href, :any, required: true

  defp sort_link(assigns) do
    next =
      cond do
        assigns.sort != assigns.key -> default_dir(assigns.key)
        assigns.dir == "desc" -> "asc"
        true -> "desc"
      end

    assigns = assign(assigns, next: next)

    ~H"""
    <.link
      patch={@href.(@key, @next)}
      id={"sort-#{@key}"}
      class={[
        "inline-flex items-center gap-0.5 hover:text-foreground",
        @sort == @key && "text-foreground"
      ]}
    >
      {@label}
      <.icon
        :if={@sort == @key}
        name={if @dir == "asc", do: "hero-chevron-up-micro", else: "hero-chevron-down-micro"}
        class="size-3"
      />
    </.link>
    """
  end

  attr :row, :map, required: true
  attr :key, :string, required: true
  attr :metric, :atom, required: true
  attr :field, :atom, required: true
  attr :max, :any, default: nil, doc: "the largest value of the column, for a small bar"

  # The table keeps only the count gate: a change is within noise when
  # either period is low confidence. An interval for each cell would be
  # too slow and too noisy.
  defp cell(assigns) do
    %{row: row, metric: metric, field: field} = assigns
    previous = row.previous
    value = Map.fetch!(row, field)
    low = value && Metrics.low_confidence(metric, row)

    change =
      previous &&
        Metrics.change(metric, value, Map.fetch!(previous, field),
          noise: Metrics.few?(metric, row) or Metrics.few?(metric, previous)
        )

    assigns = assign(assigns, value: value, low: low, change: change)

    ~H"""
    <span class={@low && "text-muted-foreground"}>{Metrics.format(@metric, @value)}</span>
    <span
      :if={@max && @max > 0}
      class="ml-auto mt-1 block h-1.5 w-20 overflow-hidden rounded-full bg-muted"
      aria-hidden="true"
    >
      <span
        class="block h-full rounded-full bg-chart-2"
        style={"width: #{share(@value || 0, @max)}%"}
      />
    </span>
    <.low_confidence
      :if={@low}
      id={"low-#{@key}-#{@row.person || "none"}"}
      n={elem(@low, 0)}
      unit={elem(@low, 1)}
      class="block"
    />
    <.change :if={@change} change={@change} class="mt-0.5 block w-fit ml-auto" />
    """
  end

  @doc "A value of a column of the people table in the unit of its metric."
  def format(key, value), do: key |> column() |> elem(0) |> Metrics.format(value)

  @doc "The points of the person map from the rows of `Geared.Analytics.People.numbers/1`."
  def map_points(rows) do
    for row <- rows, row.person do
      interactive = row.deliveries - row.autonomous_deliveries

      %{
        label: row.person |> String.split("@") |> hd(),
        hours: row.human_hours,
        deliveries: interactive,
        escape: row.escape,
        small: row.small.leverage,
        title:
          "#{row.person}: #{interactive} deliveries in #{format("hours", row.human_hours)}, " <>
            "#{format("leverage", row.ratio)}, #{format("slip", row.escape)} reverted or failed" <>
            if(row.small.leverage, do: ", low confidence", else: "")
      }
    end
  end

  @trend [
    {"leverage", "Changes per human hour", :ratio, :leverage},
    {"cost", "Cost per change", :spend_per_delivery, :cost},
    {"slip", "Reverted or failed share", :escape, :slip}
  ]

  attr :weeks, :list, required: true, doc: "`Geared.Analytics.People.trend/1`"

  def trend(assigns) do
    charts =
      for {key, label, field, small} <- @trend do
        points =
          for {until, row} <- assigns.weeks,
              do: {until, row && Map.fetch!(row, field), row && row.small[small]}

        {key, label, points}
      end

    assigns = assign(assigns, charts: charts)

    ~H"""
    <div class="grid gap-3 lg:grid-cols-3">
      <.card :for={{key, label, points} <- @charts} id={"trend-#{key}"} title={label}>
        <PeopleViz.trend_line
          id={"trend-chart-#{key}"}
          label={"#{label} for each of the last 8 weeks"}
          points={points}
          format={&format(key, &1)}
          axis_format={if key == "cost", do: &usd_short/1, else: &format(key, &1)}
        />
      </.card>
    </div>
    <details id="trend-table" class="text-xs">
      <summary class="cursor-pointer text-muted-foreground hover:text-foreground">
        Table view of the weeks
      </summary>
      <div class="overflow-x-auto">
        <table class="mt-2 w-full">
          <thead>
            <tr class="text-left text-muted-foreground">
              <th class="py-1 pr-3 font-medium">Week to</th>
              <th class="py-1 pr-3 text-right font-medium">Changes per hour</th>
              <th class="py-1 pr-3 text-right font-medium">Cost per change</th>
              <th class="py-1 pr-3 text-right font-medium">Reverted or failed</th>
              <th class="py-1 pr-3 text-right font-medium">Deliveries</th>
              <th class="py-1 text-right font-medium">Human hours</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={{until, row} <- @weeks} class="border-t border-border">
              <td class="py-1 pr-3 text-muted-foreground">{Calendar.strftime(until, "%b %-d")}</td>
              <td class="py-1 pr-3 text-right tabular-nums">
                {format("leverage", row && row.ratio)}
              </td>
              <td class="py-1 pr-3 text-right tabular-nums">
                {format("cost", row && row.spend_per_delivery)}
              </td>
              <td class="py-1 pr-3 text-right tabular-nums">{format("slip", row && row.escape)}</td>
              <td class="py-1 pr-3 text-right tabular-nums">
                {format("deliveries", row && row.deliveries)}
              </td>
              <td class="py-1 text-right tabular-nums">{format("hours", row && row.human_hours)}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </details>
    <p class="text-xs text-muted-foreground">
      Each point is one week of 7 days. A hollow point is low confidence. A week without a delivery has no cost per change and no reverted or failed share.
    </p>
    """
  end

  attr :profile, :map, required: true, doc: "`Geared.Analytics.Profile.profile/1`"
  attr :configs, :list, required: true, doc: "`Geared.Analytics.configs/1`"

  def profile(assigns) do
    ~H"""
    <div class="grid gap-6 lg:grid-cols-2">
      <section id="profile-models">
        <.subhead>Agents and models</.subhead>
        <table :if={@profile.models != []} class="w-full text-sm">
          <thead>
            <tr>
              <.th>Model</.th>
              <.th numeric>Sessions</.th>
              <.th numeric>Spend</.th>
            </tr>
          </thead>
          <tbody class="text-xs">
            <tr
              :for={m <- @profile.models}
              id={"profile-model-#{m.agent}-#{m.model}"}
              class="border-t border-border"
            >
              <td class="py-2 pr-4">
                <span
                  class="mr-1.5 inline-block size-2.5 rounded-sm align-middle"
                  style={"background: #{agent_color(m.agent)}"}
                />
                <span class="text-sm">{m.model}</span>
                <span class="text-muted-foreground">{agent_label(m.agent)}</span>
              </td>
              <td class="py-2 pr-4 text-right tabular-nums">
                {m.sessions} <span class="text-muted-foreground">{pct(m.session_share)}</span>
              </td>
              <td class="py-2 text-right tabular-nums">
                {usd(m.spend)} <span class="text-muted-foreground">{pct(m.spend_share)}</span>
              </td>
            </tr>
          </tbody>
        </table>
        <.empty :if={@profile.models == []}>No model requests in this period.</.empty>
      </section>

      <section id="profile-work">
        <.subhead>How they work</.subhead>
        <dl class="divide-y divide-border text-sm">
          <div class="flex justify-between gap-4 py-2">
            <dt>Approvals by a rule</dt>
            <dd id="profile-auto-approve" class="tabular-nums">
              {if @profile.approvals.share,
                do:
                  "#{pct(@profile.approvals.share)} of #{@profile.approvals.by_rule + @profile.approvals.by_hand}",
                else: "–"}
            </dd>
          </div>
          <div :for={m <- @profile.modes} class="flex justify-between gap-4 py-2">
            <dt>Permission mode <code>{m.mode}</code></dt>
            <dd class="tabular-nums">{pct(m.share)} of turns</dd>
          </div>
          <div :if={@profile.modes == []} class="py-2 text-muted-foreground">
            No permission mode in the data. The mode comes from the hook prompt.
          </div>
        </dl>
      </section>

      <.name_list
        id="profile-mcp"
        title="MCP servers"
        items={for s <- @profile.mcp, do: {s.server, "#{s.calls} calls, #{s.sessions} sessions"}}
        empty="No MCP tool calls in this period."
      />
      <.name_list
        id="profile-commands"
        title="Slash commands"
        items={for c <- @profile.commands, do: {"/" <> c.name, "#{c.turns} turns"}}
        empty="No slash commands in this period."
      />
      <.name_list
        id="profile-subagents"
        title="Subagent types"
        items={
          for s <- @profile.subagents,
              do: {s.type, "#{s.sessions} sessions, #{usd(s.spend)}"}
        }
        empty="No subagents in this period."
      />
      <.name_list
        id="profile-configs"
        title="Configuration groups"
        items={
          for c <- @configs,
              do: {String.slice(c.fingerprint || "none", 0, 12), "#{c.sessions} sessions"}
        }
        empty="No configuration fingerprint in this period. The hook sends it at the start of each session."
      />
    </div>
    <p class="mt-3 text-xs text-muted-foreground">
      A session that uses two models counts for each model. Approvals by a rule: the tool calls that the configuration or a hook approved, of all approvals. The permission mode is the mode of each human turn. A configuration group is the sessions with the same fingerprint of CLAUDE.md, AGENTS.md and the skills (see the configurations page).
    </p>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :items, :list, required: true
  attr :empty, :string, required: true

  defp name_list(assigns) do
    ~H"""
    <section id={@id}>
      <.subhead>{@title}</.subhead>
      <ul :if={@items != []} class="divide-y divide-border text-sm">
        <li :for={{name, detail} <- @items} class="flex justify-between gap-4 py-2">
          <span class="truncate font-mono text-xs">{name}</span>
          <span class="shrink-0 text-xs tabular-nums text-muted-foreground">{detail}</span>
        </li>
      </ul>
      <.empty :if={@items == []}>{@empty}</.empty>
    </section>
    """
  end

  slot :inner_block, required: true

  defp subhead(assigns) do
    ~H"""
    <p class="mb-2 text-[11px] font-semibold uppercase tracking-[0.1em] text-muted-foreground">
      {render_slot(@inner_block)}
    </p>
    """
  end

  defp pct(nil), do: "–"
  defp pct(share), do: "#{round(share * 100)}%"
end
