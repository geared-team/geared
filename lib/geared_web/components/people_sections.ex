defmodule GearedWeb.PeopleSections do
  @moduledoc """
  The per-person sections of the adoption page and the person page: the
  table of each person, the points of the person map of the home page and
  the "Show outcomes" switch.
  """

  use GearedWeb, :html

  alias Geared.Analytics.{Practices, Stages}
  alias GearedWeb.{Metrics, PeopleViz}

  # The adoption columns of the people table: {sort key, header, row field}.
  @adoption [
    {"stage", "Stage", :stage_rank},
    {"days", "Active days", :days}
  ]

  # {sort key, metric of `GearedWeb.Metrics`, row field}
  # The totals show always, after the adoption columns.
  @totals [
    {"deliveries", :deliveries, :deliveries},
    {"hours", :human_hours, :human_hours},
    {"spend", :spend, :spend},
    {"sessions", :sessions, :sessions}
  ]

  # The outcome ratios show only with the "Show outcomes" switch.
  @outcomes [
    {"leverage", :leverage, :ratio},
    {"cost", :cost_per_change, :spend_per_delivery},
    {"slip", :escape_rate, :escape},
    {"size", :median_size, :median_size}
  ]

  @doc "The sort keys of the outcome ratios, which show only with the switch."
  def outcome_keys, do: Enum.map(@outcomes, &elem(&1, 0))

  @doc "The first direction of a sort key: names from A to Z, numbers from the largest."
  def default_dir("person"), do: "asc"
  def default_dir(_key), do: "desc"

  @doc """
  The rows of `Geared.Analytics.People.numbers/1` with the adoption of
  each person: `stage`, `stage_rank` (`Geared.Analytics.Stages.rank/1`),
  `days` and `weekly` from `persons` (the stages of
  `Geared.Analytics.People.adoption/2`, by lower case email), and
  `practices` from `practices` (`Geared.Analytics.Practices.by_person/1`).
  A row without a stage or practices has nil.
  """
  def with_adoption(rows, persons, practices) do
    for row <- rows do
      key = row.person && String.downcase(row.person)
      stage = key && persons[key]

      Map.merge(row, %{
        stage: stage && stage.stage,
        stage_rank: stage && Stages.rank(stage.stage),
        days: stage && stage.days,
        weekly: stage && stage.weekly,
        practices: key && practices[key]
      })
    end
  end

  @doc """
  The rows sorted by `key` in `dir` (`"asc"` or `"desc"`). For a ratio
  column, a row with a low confidence value
  (`GearedWeb.Metrics.low_confidence/2`) sorts after the other rows, so a
  ratio from 2 deliveries does not lead the table. A row without a value
  sorts last in both directions, and the row without a person is always
  last.
  """
  def sort(rows, key, dir) do
    {metric, field} = sort_field(key)
    {known, unknown} = Enum.split_with(rows, &(&1.person != nil))
    {valued, empty} = Enum.split_with(known, &(Map.get(&1, field) != nil))

    {low, stable} =
      Enum.split_with(valued, &(metric != nil and Metrics.low_confidence(metric, &1) != nil))

    # Equal values keep the name order in both directions.
    before? = fn a, b ->
      {x, y} = {Map.fetch!(a, field), Map.fetch!(b, field)}

      cond do
        x == y -> a.person <= b.person
        dir == "asc" -> x < y
        true -> x > y
      end
    end

    Enum.sort(stable, before?) ++
      Enum.sort(low, before?) ++
      Enum.sort_by(empty, & &1.person) ++ unknown
  end

  defp sort_field("person"), do: {nil, :person}

  defp sort_field(key) do
    case List.keyfind(@adoption, key, 0) do
      {_, _, field} -> {nil, field}
      nil -> column(key)
    end
  end

  defp column(key) do
    {_, metric, field} = List.keyfind(@totals ++ @outcomes, key, 0)
    {metric, field}
  end

  attr :rows, :list, required: true
  attr :teams, :map, default: nil, doc: "person => team, nil without teams"
  attr :sort, :string, required: true
  attr :dir, :string, required: true
  attr :href, :any, required: true, doc: "sort key and direction => the URL of the page"
  attr :range_query, :map, default: %{}, doc: "the window of the page, for the person links"
  attr :outcomes, :boolean, default: false, doc: "show the outcome ratios"

  attr :max, :map,
    default: nil,
    doc: "sort key => the largest value of the column, for a small bar in its cells, or nil"

  @doc """
  The table of each person: the adoption columns first (the stage with
  the active days of each of the last 8 weeks, the active days in the
  stage window and the practices), then the totals. The outcome ratios
  show only with `outcomes`. The rows need `with_adoption/3`.
  """
  def numbers_table(assigns) do
    {deliveries, hours} = Geared.Analytics.People.min_sample()

    assigns =
      assign(assigns,
        adoption: @adoption,
        columns: if(assigns.outcomes, do: @totals ++ @outcomes, else: @totals),
        min_deliveries: deliveries,
        min_hours: hours
      )

    ~H"""
    <div class="overflow-x-auto">
      <table id="person-numbers-table" class="w-full text-sm">
        <thead>
          <tr>
            <.th>
              <.sort_link key="person" label="Person" sort={@sort} dir={@dir} href={@href} />
            </.th>
            <.th :if={@teams}>Team</.th>
            <.th :for={{key, label, _} <- @adoption}>
              <.sort_link key={key} label={label} sort={@sort} dir={@dir} href={@href} />
            </.th>
            <.th>Practices</.th>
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
            <td class="py-2.5 pr-4 text-xs">
              <span
                :if={row.stage}
                id={"stage-#{row.person}"}
                class="flex items-center gap-2 whitespace-nowrap"
              >
                <PeopleViz.sparkline id={"spark-#{row.person}"} weeks={row.weekly} />
                {Stages.label(row.stage)}
              </span>
            </td>
            <td id={"days-#{row.person || "none"}"} class="py-2.5 pr-4 tabular-nums">
              {row.days || "–"}
            </td>
            <td class="py-2.5 pr-4 text-xs">
              <.practices id={"practices-#{row.person || "none"}"} practices={row.practices} />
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
    <.how id="person-numbers-how">
      <p>
        Stage and active days: the active days of the person in the {Stages.window_days()} days to the end of the range. The bars show the active days of each of the last 8 weeks. Practices: the share of the interactive sessions of the person with each practice, of the sessions that send the signal. The table sorts by name until you pick a column.
      </p>
      <p :if={@outcomes}>
        {Metrics.label(:leverage)}. {Metrics.label(:cost_per_change)}. {Metrics.label(:escape_rate)}. {Metrics.label(
          :median_size
        )}. Direct pushes have no line counts, so the median does not include them. The definitions are the same as for the team. A person row adds up to the team for delivered changes, human hours and spend. A ratio of the team is not the mean of the ratios of its people. Low confidence: fewer than {@min_deliveries} delivered changes, or for changes per human hour also fewer than {@min_hours} human hours. Such a ratio has an error of about a third or more, and it sorts after the other values. For Median size, the label marks a median from fewer than {@min_deliveries} pull requests with line counts. The arrows show the change from the previous period of the same length, and only when the data covers that period. A change is within noise when either period is low confidence.
      </p>
    </.how>
    """
  end

  attr :id, :string, required: true
  attr :practices, :list, required: true, doc: "`{key, share}` of each practice, or nil"

  # The practices that the person used, with their share. A practice
  # without a share is not collected for the person.
  defp practices(assigns) do
    labels = Map.new(Practices.all())
    used = for {key, share} <- assigns.practices || [], share && share > 0, do: {key, share}
    collected? = Enum.any?(assigns.practices || [], fn {_, share} -> share != nil end)
    assigns = assign(assigns, labels: labels, used: used, collected?: collected?)

    ~H"""
    <span id={@id} class="flex flex-wrap gap-1">
      <span
        :for={{key, share} <- @used}
        class="whitespace-nowrap rounded-full bg-muted px-2 py-0.5"
        title={"#{@labels[key]}: #{Metrics.percent(share)} of the sessions with the signal"}
      >
        {@labels[key]} {Metrics.percent(share)}
      </span>
      <span :if={@used == [] and @collected?} class="text-muted-foreground">None</span>
      <span :if={!@collected?} class="text-muted-foreground">Not collected</span>
    </span>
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

  attr :on, :boolean, required: true
  attr :patch, :string, required: true, doc: "the same page with the switch the other way"

  @doc """
  The "Show outcomes" switch (`outcomes=1`) of the adoption page and the
  person page. The outcome ratios show only when it is on.
  """
  def outcomes_switch(assigns) do
    ~H"""
    <.link
      id="outcomes-switch"
      role="switch"
      aria-checked={to_string(@on)}
      patch={@patch}
      class="inline-flex items-center gap-2 text-sm text-muted-foreground hover:text-foreground"
    >
      <span class={[
        "relative inline-block h-4 w-7 rounded-full transition-colors",
        if(@on, do: "bg-accent-ink", else: "bg-muted")
      ]}>
        <span class={[
          "absolute top-0.5 size-3 rounded-full bg-card shadow transition-all",
          if(@on, do: "left-3.5", else: "left-0.5")
        ]} />
      </span>
      Show outcomes
    </.link>
    """
  end

  @doc "The `query` of a page with the switch on or off."
  def outcomes_query(query, true), do: Map.put(query, "outcomes", "1")
  def outcomes_query(query, false), do: Map.delete(query, "outcomes")
end
