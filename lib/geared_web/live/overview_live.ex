defmodule GearedWeb.OverviewLive do
  @moduledoc """
  The home page: three answers (Leverage, Cost, Slip) for the period, by
  team, and the findings that point at something to change.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.Allocation
  alias GearedWeb.{CostViz, Leverage, Metrics}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
    report = Leverage.report_data(filters, nil, DateRange.query(socket.assigns.range))
    overview = report.period.overview
    teams = Allocation.split(overview.teams, overview.total.spend, & &1.team, & &1.spend)

    assign(socket,
      no_data?: is_nil(Analytics.first_time()),
      overview: overview,
      teams: teams,
      # The team rows end with the row of the spend without a team.
      team_rows: teams.rows ++ [Enum.find(overview.teams, &is_nil(&1.team)) || unassigned(teams)],
      report: report
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Overview">
        Leverage, measured
        <:subtitle>
          What the agents delivered for the human attention and the money they took, and whether it lasted.
        </:subtitle>
      </.page_header>

      <.card :if={@no_data?} id="connect-first" title="No agent data yet">
        <p class="text-sm">
          Connect an agent to see its first session here. It takes one command.
          <.link navigate={~p"/setup"} class="font-medium underline">Open the setup page</.link>
        </p>
      </.card>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <Leverage.report report={@report} />

      <.card id="by-team" title="By team" synced={@report.synced}>
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Team</.th>
                <.metric_th
                  :for={
                    metric <-
                      ~w(deliveries human_hours interactive_deliveries leverage spend cost_per_change)a
                  }
                  metric={metric}
                />
                <.th numeric>Survival</.th>
                <.th numeric>Follow-up commits</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={t <- @team_rows}
                id={"by-team-#{t.team || "none"}"}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4 text-sm">
                  <.link
                    :if={t.team}
                    navigate={Filters.path(@range, @access, "/sessions", team: t.team)}
                    class="hover:text-accent-ink"
                  >
                    {t.team}
                  </.link>
                  <span :if={!t.team}>Unassigned</span>
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:deliveries, t.deliveries)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:human_hours, if(t.human_hours > 0, do: t.human_hours))}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:interactive_deliveries, t.deliveries - t.autonomous_deliveries)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:leverage, t.ratio)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:spend, if(t.spend > 0 or is_nil(t.team), do: t.spend))}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:cost_per_change, t.spend_per_delivery)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {pct(t.survival)}
                </td>
                <td class="py-2.5 text-right tabular-nums">{pct(t.rework)}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <CostViz.coverage id="team-coverage" noun="Teams" coverage={@teams.coverage} />
        <p class="mt-3 text-xs text-muted-foreground">
          A delivery is an agent pull request merged in the period, or an agent commit that reached the default branch in the period without a pull request. Delivered counts the deliveries of all sessions. Leverage counts only the interactive deliveries, because an autonomous session has no human hours. Human hours are the time inside each turn until 15 minutes after the last human action, and the wait after the turn, merged over the parallel sessions of each person. A wait of more than 15 minutes is time away. The token cost per delivered change divides all agent spend at API list price by the deliveries, so work that did not ship counts too. Unassigned is the work of sessions without a team.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  attr :metric, :atom, required: true

  # A column header with the name of the metric and its base.
  defp metric_th(assigns) do
    ~H"""
    <.th numeric>
      <span id={"by-team-head-#{@metric}"} title={Metrics.label(@metric)}>
        {Metrics.name(@metric)}
        <span class="block text-[10px] font-normal normal-case tracking-normal">
          {Metrics.short(@metric)}
        </span>
      </span>
    </.th>
    """
  end

  # The Unassigned row when all spend has a team.
  defp unassigned(teams) do
    %{
      team: nil,
      deliveries: 0,
      autonomous_deliveries: 0,
      human_hours: 0.0,
      ratio: nil,
      spend: teams.unassigned,
      spend_per_delivery: nil,
      survival: nil,
      rework: nil
    }
  end

  defp pct(nil), do: "–"
  defp pct(share), do: "#{round(share * 100)}%"
end
