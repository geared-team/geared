defmodule GearedWeb.PeopleSections do
  @moduledoc """
  The per-person sections of the people page and the person page: the
  table of Leverage, Cost and Slip by person with its map, the agent fleet
  of a team, the weekly trend of one person and their agent profile.
  """

  use GearedWeb, :html

  alias GearedWeb.{Answers, PeopleViz}

  # {sort key, header, row field, whether a rise is good, small-sample key}
  @columns [
    {"leverage", "Leverage", :ratio, :up, :leverage},
    {"cost", "Cost", :spend_per_delivery, :down, :cost},
    {"slip", "Slip", :escape, :down, :slip},
    {"size", "Median size", :median_size, nil, :size},
    {"deliveries", "Deliveries", :deliveries, :up, nil},
    {"hours", "Human hours", :human_hours, nil, nil},
    {"spend", "Spend", :spend, nil, nil},
    {"sessions", "Sessions", :sessions, nil, nil}
  ]

  @doc "The sort keys of the people table."
  def sort_keys, do: ["person" | Enum.map(@columns, &elem(&1, 0))]

  @doc """
  The rows of `Geared.Analytics.People.numbers/1` sorted by `key` in `dir`
  (`"asc"` or `"desc"`). For a ratio column, a row with a small sample sorts
  after the rows with a stable sample, so a ratio from 2 deliveries does not
  lead the table. A row without a value sorts last in both directions, and
  the row without a person is always last.
  """
  def sort(rows, key, dir) do
    {field, small} = if key == "person", do: {:person, nil}, else: column(key)
    {known, unknown} = Enum.split_with(rows, &(&1.person != nil))
    {valued, empty} = Enum.split_with(known, &(Map.fetch!(&1, field) != nil))

    {small_rows, stable} =
      Enum.split_with(valued, &(small != nil and Geared.Analytics.People.small_sample(&1)[small]))

    order = if dir == "asc", do: :asc, else: :desc

    Enum.sort_by(stable, &Map.fetch!(&1, field), order) ++
      Enum.sort_by(small_rows, &Map.fetch!(&1, field), order) ++
      Enum.sort_by(empty, & &1.person) ++ unknown
  end

  defp column(key) do
    {_, _, field, _, small} = List.keyfind(@columns, key, 0)
    {field, small}
  end

  attr :rows, :list, required: true
  attr :teams, :map, required: true, doc: "person => team"
  attr :sort, :string, required: true
  attr :dir, :string, required: true
  attr :href, :any, required: true, doc: "sort key and direction => the URL of the page"
  attr :range_query, :map, default: %{}, doc: "the window of the page, for the person links"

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
            <.th>Team</.th>
            <.th :for={{key, label, _, _, _} <- @columns} numeric>
              <.sort_link key={key} label={label} sort={@sort} dir={@dir} href={@href} />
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
            <td class="py-2.5 pr-4">{@teams[row.person] || "–"}</td>
            <td
              :for={{key, _, field, better, small} <- @columns}
              class="py-2.5 pr-4 text-right tabular-nums last:pr-0"
            >
              <.cell row={row} key={key} field={field} better={better} small={small} />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <p class="mt-3 text-xs text-muted-foreground">
      Leverage: deliveries of interactive sessions per human hour. Cost: spend per delivery. Slip: the share of deliveries that escaped. Median size: the median of the lines added plus the lines deleted in the merged pull requests of interactive sessions. Direct pushes have no line counts, so the median does not include them. The definitions are the same as for the team. A person row adds up to the team for deliveries, human hours and spend. A ratio of the team is not the mean of the ratios of its people. * A small sample: fewer than {@min_deliveries} deliveries, or for Leverage also fewer than {@min_hours} human hours. Such a ratio has an error of about a third or more. For Median size, a star marks a median from fewer than {@min_deliveries} pull requests with line counts. The arrows show the change from the previous period of the same length, and only when the data covers that period.
    </p>
    """
  end

  attr :key, :string, required: true
  attr :label, :string, required: true
  attr :sort, :string, required: true
  attr :dir, :string, required: true
  attr :href, :any, required: true

  defp sort_link(assigns) do
    next = if assigns.sort == assigns.key and assigns.dir == "desc", do: "asc", else: "desc"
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
  attr :field, :atom, required: true
  attr :better, :atom, default: nil
  attr :small, :atom, default: nil

  defp cell(assigns) do
    %{row: row, field: field, small: small} = assigns
    previous = row.previous
    thin? = small && row.small[small] && Map.fetch!(row, field) != nil

    delta =
      cond do
        is_nil(previous) ->
          nil

        small && (thin? or Geared.Analytics.People.small_sample(previous)[small]) ->
          nil

        true ->
          Answers.delta(
            Map.fetch!(row, field),
            Map.fetch!(previous, field),
            assigns.better || :up
          )
      end

    assigns = assign(assigns, value: Map.fetch!(row, field), thin?: thin?, delta: delta)

    ~H"""
    <span class={@thin? && "text-muted-foreground"}>
      {format(@key, @value)}<span
        :if={@thin?}
        title="Small sample"
        class="ml-0.5 text-muted-foreground"
      >*</span>
    </span>
    <span
      :if={@delta}
      title="Change from the previous period"
      class={["block text-[11px]", tone(@better && elem(@delta, 1))]}
    >
      {elem(@delta, 0)}
    </span>
    """
  end

  defp tone(:good), do: "text-success"
  defp tone(:bad), do: "text-warning"
  defp tone(_), do: "text-muted-foreground"

  @doc "A value of the people table in its unit."
  def format(_key, nil), do: "–"
  def format("leverage", v), do: "#{number(v)} / h"
  def format(key, v) when key in ["cost", "spend"], do: usd(v)
  def format("slip", v), do: "#{round(v * 100)}%"
  def format("size", v), do: "#{int(v)} lines"
  def format("hours", v), do: "#{:erlang.float_to_binary(v * 1.0, decimals: 1)} h"
  def format(_key, v), do: int(v)

  # Two digits after the first one that is not zero, so a ratio under 1 per
  # hour still compares.
  defp number(n) when n >= 10, do: "#{round(n)}"
  defp number(n) when n >= 1, do: :erlang.float_to_binary(n * 1.0, decimals: 1)
  defp number(n), do: :erlang.float_to_binary(n * 1.0, decimals: 2)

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
            "Leverage #{format("leverage", row.ratio)}, escape rate #{format("slip", row.escape)}" <>
            if(row.small.leverage, do: ", small sample", else: "")
      }
    end
  end

  @fleet_colors ["var(--chart-1)", "var(--chart-2)", "var(--chart-3)", "var(--chart-4)"]

  attr :fleet, :map, required: true, doc: "`Geared.Analytics.Profile.fleet/2`"
  attr :bucket, :string, required: true

  def fleet(assigns) do
    rows = assigns.fleet.rows

    top =
      rows
      |> Enum.group_by(&{&1.agent, &1.model}, & &1.spend)
      |> Enum.sort_by(fn {_, spend} -> -Enum.sum(spend) end)
      |> Enum.take(4)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    key = fn r -> if {r.agent, r.model} in top, do: {r.agent, r.model}, else: :other end

    series =
      Enum.zip_with(top, @fleet_colors, fn {agent, model} = k, color ->
        {k, "#{model} (#{agent_label(agent)})", color}
      end) ++
        if(Enum.any?(rows, &(key.(&1) == :other)),
          do: [{:other, "Other models", "var(--muted-foreground)"}],
          else: []
        )

    values = fn measure ->
      Enum.reduce(rows, %{}, fn r, acc ->
        Map.update(
          acc,
          {r.bucket, key.(r)},
          Map.fetch!(r, measure),
          &(&1 + Map.fetch!(r, measure))
        )
      end)
    end

    label =
      if assigns.bucket == "day",
        do: &Calendar.strftime(&1, "%b %-d"),
        else: &"Week of #{Calendar.strftime(&1, "%b %-d")}"

    assigns =
      assign(assigns,
        series: series,
        sessions: values.(:sessions),
        spend: values.(:spend),
        label: label
      )

    ~H"""
    <div class="grid gap-3 sm:grid-cols-3">
      <.stat id="fleet-mcp" label="MCP servers" value={"#{@fleet.mcp}"} hint="in use in the period" />
      <.stat
        id="fleet-commands"
        label="Slash commands"
        value={"#{@fleet.commands}"}
        hint="in use in the period"
      />
      <.stat
        id="fleet-subagents"
        label="Subagent types"
        value={"#{@fleet.subagents}"}
        hint="in use in the period"
      />
    </div>
    <div :if={@series != []} class="mt-4">
      <div class="flex flex-wrap items-center gap-2 text-xs">
        <span class="text-muted-foreground">Measure:</span>
        <.pill_group>
          <button
            :for={{m, text} <- [{"sessions", "Sessions"}, {"spend", "Spend"}]}
            id={"fleet-by-#{m}"}
            type="button"
            aria-pressed={to_string(m == "sessions")}
            class="fleet-measure rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground aria-pressed:bg-primary aria-pressed:text-primary-foreground aria-pressed:shadow-primary"
            phx-click={
              JS.set_attribute({"aria-pressed", "false"}, to: ".fleet-measure")
              |> JS.set_attribute({"aria-pressed", "true"})
              |> JS.hide(to: "#fleet-#{if m == "sessions", do: "spend", else: "sessions"}")
              |> JS.show(to: "#fleet-#{m}")
            }
          >
            {text}
          </button>
        </.pill_group>
      </div>
      <div id="fleet-sessions" class="mt-3">
        <PeopleViz.stacked_area
          id="fleet-chart-sessions"
          label="Sessions by agent and model"
          buckets={@fleet.buckets}
          series={@series}
          values={@sessions}
          format={&int/1}
          bucket_label={@label}
        />
      </div>
      <div id="fleet-spend" class="mt-3 hidden">
        <PeopleViz.stacked_area
          id="fleet-chart-spend"
          label="Spend by agent and model"
          buckets={@fleet.buckets}
          series={@series}
          values={@spend}
          format={&usd_short/1}
          bucket_label={@label}
        />
      </div>
    </div>
    <.empty :if={@series == []}>No model requests in this period.</.empty>
    <p class="mt-3 text-xs text-muted-foreground">
      The four models with the most spend in the period have their own color. The other models are gray. A session that uses two models counts for each model, so the sessions of the models can add up to more than the sessions of the team. An MCP server is the server part of a tool name that starts with <code>mcp__</code>. Claude Code sends
      <code>custom</code>
      or <code>mcp</code>
      for the slash commands of a project or of an MCP server, so each of these counts as one command.
    </p>
    """
  end

  @trend [
    {"leverage", "Leverage", :ratio, :leverage},
    {"cost", "Cost", :spend_per_delivery, :cost},
    {"slip", "Slip", :escape, :slip}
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
              <th class="py-1 pr-3 text-right font-medium">Leverage</th>
              <th class="py-1 pr-3 text-right font-medium">Cost</th>
              <th class="py-1 pr-3 text-right font-medium">Slip</th>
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
      Each point is one week of 7 days. A hollow point is a small sample. A week without a delivery has no Cost and no Slip.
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
