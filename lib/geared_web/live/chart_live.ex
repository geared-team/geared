defmodule GearedWeb.ChartLive do
  use GearedWeb, :live_view
  on_mount {GearedWeb.DateRange, "30d"}

  alias GearedWeb.{
    ChartLinks,
    ComparisonCharts,
    DeliveryCharts,
    SpendCharts,
    FlowCharts,
    WeeklyCharts,
    ToolCharts
  }

  @impl true
  def mount(_, _, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Geared.Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _, socket) do
    section = socket.assigns.live_action
    lead = socket.assigns.current_scope.role in ["admin", "lead"]

    with {id, chart} <- ChartLinks.find(section, params["view"]),
         true <- ChartLinks.allowed?(id, lead),
         true <- section != :adoption or params["outcomes"] == "1" do
      level =
        if section == :person or
             (section in [:context, :delivery] and params["person"] not in [nil, ""]),
           do: :person,
           else: :team

      authorize(socket, params, level, fn socket ->
        if section == :person and socket.assigns[:logged_person] != socket.assigns.access.person do
          Geared.Accounts.log_page_view(
            socket.assigns.current_scope,
            socket.assigns.access.person
          )
        end

        socket
        |> assign(
          chart: chart,
          chart_id: id,
          lead: lead,
          params: params,
          logged_person: socket.assigns.access.person,
          page_title: chart.title
        )
        |> load()
      end)
    else
      _ ->
        {:noreply,
         push_navigate(socket,
           to:
             if(section == :adoption and lead,
               do: Filters.nav_path("/adoption", params),
               else: "/"
             )
         )}
    end
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{range: range, access: access, chart_id: id, params: params, chart: chart} = socket.assigns
    filters = DateRange.filters(range, access)
    query = ChartLinks.query(range, access)

    query =
      if chart.section in [:person, :adoption] and params["outcomes"] == "1",
        do: Map.put(query, :outcomes, 1),
        else: query

    query =
      if id in ["N5", "P3"] and is_binary(params["split"]),
        do: Map.put(query, :split, params["split"]),
        else: query

    {base, label, back} = ChartLinks.parent(chart.section, query)

    {label, back} =
      if chart.section == :delivery and access.person != nil,
        do: {"Delivery (all people)", Map.delete(back, :person)},
        else: {label, back}

    mod = component_for(id)

    assign(socket,
      filters: filters,
      query: query,
      component: mod,
      data: mod.load(id, filters, params),
      base: base,
      back: base <> "?" <> URI.encode_query(back),
      parent_label: label
    )
  end

  defp component_for(id) when id in ~w(P1 P2 C1 C10), do: WeeklyCharts
  defp component_for(id) when id in ~w(C7 P4 C4), do: DeliveryCharts
  defp component_for(id) when id in ~w(N5 P3 P10), do: SpendCharts
  defp component_for(id) when id in ~w(C6 C6b C6c A2), do: FlowCharts
  defp component_for("T" <> _), do: ToolCharts
  defp component_for(_), do: ComparisonCharts

  defp visual(assigns), do: assigns.component.chart(assigns)

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range} current_path={@base}>
      <div id="chart-detail" class="min-w-0 space-y-5">
        <.link
          navigate={@back}
          id="chart-back"
          class="inline-flex max-w-full items-center gap-1 text-sm font-medium text-accent-ink hover:underline"
        >
          <.icon name="hero-arrow-left-micro" class="size-4 shrink-0" /><span class="truncate">{@parent_label}</span>
        </.link>
        <.page_header>{@chart.title}</.page_header>
        <Filters.bar range={@range} access={@access} teams={@known_teams} />
        <div class="flex flex-wrap items-center justify-between gap-3">
          <nav
            :if={length(@chart.options) > 1}
            aria-label="Chart views"
            id="chart-views"
            class="flex flex-wrap gap-1 rounded-xl bg-muted p-1"
          >
            <.link
              :for={{id, slug, label} <- @chart.options}
              patch={ChartLinks.path(id, @query)}
              id={"view-#{slug}"}
              aria-current={@chart_id == id && "page"}
              class="rounded-lg px-3 py-1.5 text-sm font-medium text-muted-foreground hover:text-foreground aria-[current=page]:bg-card aria-[current=page]:text-foreground aria-[current=page]:shadow-sm"
            >
              {label}
            </.link>
          </nav>
          <div :if={@range.stopped} id="freshness" class="text-xs text-warning">
            <GearedWeb.PageAnswer.no_data_since range={@range} />
          </div>
        </div>
        <div
          id="chart-visual"
          data-chart-view={@chart_id}
          phx-hook="ChartTip"
          aria-label={@chart.title}
        >
          <GearedWeb.Charts.close_chart label={@chart.title} />
          <div class="chart-page-expand flex justify-end">
            <GearedWeb.Charts.expand id="chart-visual" />
          </div>
          <.visual
            component={@component}
            id={@chart_id}
            data={@data}
            filters={@filters}
            query={@query}
            range={@range}
            lead={@lead}
            teams={@teams?}
            params={@params}
          />
        </div>
        <ChartLinks.explore
          section={@chart.section}
          current={@chart.title}
          range={@range}
          access={@access}
          outcomes={@params["outcomes"] == "1"}
        />
      </div>
    </Layouts.app>
    """
  end
end
