defmodule GearedWeb.ChartLinks do
  @moduledoc "Chart choices, the pages they belong to and the filters their links carry."
  use Phoenix.Component
  alias GearedWeb.DateRange

  @sections %{
    home: {"/", "Home"},
    delivery: {"/delivery", "Delivery"},
    adoption: {"/adoption", "Adoption"},
    attention: {"/attention", "Attention"},
    person: {"/people", "Person"},
    spend: {"/spend", "Spend"},
    toolset: {"/toolset", "Toolset"},
    context: {"/context", "Context"}
  }

  @groups [
    {:home, "Weekly ratios", [{"P1", "ratios", "Trends"}]},
    {:home, "Daily spend and merges", [{"C7", "calendar", "Calendar"}]},
    {:delivery, "Cost of individual pull requests", [{"C4", "costs", "Distribution"}]},
    {:delivery, "Spend per merge over time", [{"P4", "trend", "Daily rate"}]},
    {:adoption, "Spend and merges",
     [
       {"N1", "cost", "Map"},
       {"N9", "cost-spread", "Team spread"},
       {"P8", "cost-volume", "Side by side"}
     ]},
    {:adoption, "Merges per human hour",
     [
       {"9", "rates", "Team spread"},
       {"1b", "output", "Hours and merges"},
       {"8", "time-share", "Share of time"}
     ]},
    {:adoption, "Weekly variation",
     [{"C1", "weekly", "Weekly dots"}, {"C10", "ranges", "Range by person"}]},
    {:adoption, "Compare people",
     [{"P2", "table", "Weekly table"}, {"6", "profiles", "Selected people"}]},
    {:attention, "Human and agent hours",
     [{"7", "hours", "By person"}, {"3", "multiplier", "Ratio map"}]},
    {:person, "Session time", [{"A2", "time", "Time breakdown"}]},
    {:person, "Sessions and pull requests", [{"C6c", "work", "Session spend"}]},
    {:spend, "Share of spend",
     [{"N5", "share", "Treemap"}, {"P3", "concentration", "Cumulative share"}]},
    {:spend, "Spend by outcome", [{"C6", "flow", "Teams"}, {"C6b", "people", "People"}]},
    {:spend, "Month end forecast", [{"P10", "forecast", "Outlook"}]},
    {:context, "Context by source",
     [{"T3", "tools", "Calls and size"}, {"T7", "sources", "Token share"}]},
    {:toolset, "Skill use", [{"T1", "usage", "Installed and used"}]},
    {:toolset, "Estimated skill cost",
     [{"T2", "cost", "Runs and size"}, {"T2tree", "share", "Treemap"}]},
    {:toolset, "Tool failures", [{"T4", "reliability", "Failure rates"}]}
  ]

  @charts (for {section, title, options} <- @groups, {id, slug, label} <- options, into: %{} do
             {id, %{section: section, title: title, options: options, slug: slug, label: label}}
           end)
  def find(section, slug) do
    Enum.find_value(@charts, fn {id, chart} ->
      if chart.section == section and chart.slug == slug, do: {id, chart}
    end)
  end

  def allowed?(id, lead) do
    lead or
      not (Map.fetch!(@charts, id).section in [:adoption, :attention] or id in ~w(N5 P3 C6 C6b))
  end

  def query(range, access) do
    Map.merge(DateRange.query(range), %{
      team: access.chosen_teams && Enum.join(access.chosen_teams, ","),
      person: access.person,
      agent: access.agent
    })
    |> Map.reject(fn {_, v} -> v in [nil, ""] end)
  end

  def parent(:person, query) do
    {person, query} = Map.pop!(query, :person)
    {"/people/" <> URI.encode_www_form(person), person, query}
  end

  def parent(section, query) do
    {path, label} = Map.fetch!(@sections, section)
    {path, label, query}
  end

  def path(id, query) do
    chart = Map.fetch!(@charts, id)
    {base, _, query} = parent(chart.section, query)
    base = if chart.section == :home, do: "", else: base
    query = if chart.section == :adoption, do: Map.put(query, :outcomes, 1), else: query

    base <>
      "/charts/" <>
      chart.slug <> "?" <> URI.encode_query(Map.reject(query, fn {_, v} -> is_nil(v) end))
  end

  attr :section, :atom, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true
  attr :outcomes, :boolean, default: false
  attr :split, :string, default: nil
  attr :current, :string, default: nil

  def explore(assigns) do
    query = query(assigns.range, assigns.access)

    links =
      for {section, title, [{id, _, _} | _]} <- @groups,
          section == assigns.section,
          allowed?(id, assigns.access.visible == :all),
          title != assigns.current do
        params =
          cond do
            id == "N5" -> Map.put(query, :split, assigns.split)
            section == :person and assigns.outcomes -> Map.put(query, :outcomes, 1)
            true -> query
          end

        {title, path(id, params)}
      end

    assigns = assign(assigns, links: links)

    ~H"""
    <nav
      :if={@links != []}
      aria-label="Explore charts"
      id="chart-links"
      class="flex flex-wrap items-center gap-2"
    >
      <span class="mr-1 text-xs font-semibold tracking-wide text-muted-foreground">
        {if @section == :adoption, do: "Compare outcomes", else: "Explore"}
      </span>
      <.link
        :for={{title, href} <- @links}
        navigate={href}
        class="inline-flex items-center gap-2 rounded-lg border border-border bg-card px-3 py-2 text-sm font-medium transition-colors hover:border-primary hover:text-primary focus-visible:outline-primary"
      >
        {title}
        <GearedWeb.CoreComponents.icon
          name="hero-arrow-up-right-micro"
          class="size-3.5 text-muted-foreground"
        />
      </.link>
    </nav>
    """
  end
end
