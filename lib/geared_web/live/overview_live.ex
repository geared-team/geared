defmodule GearedWeb.OverviewLive do
  @moduledoc """
  The home page: three answers (Leverage, Cost, Slip) for the period, by
  team, and the findings that point at something to change.
  """

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}
  alias GearedWeb.Leverage

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"all", "All time", nil}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    team = if params["team"] in [nil, ""], do: nil, else: params["team"]
    authorize(socket, params, :team, &(&1 |> assign(range: range, team: team) |> load()))
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()
    first = Analytics.first_time()

    since =
      if days,
        do: DateTime.add(now, -days * 86_400),
        else: first || DateTime.add(now, -30 * 86_400)

    filters = Map.merge(socket.assigns.access, %{since: since, until: now})
    period = Analytics.period(filters)

    assign(socket,
      no_data?: is_nil(first),
      overview: period.overview,
      report: Leverage.report_data(filters, period),
      teams: Analytics.teams(socket.assigns.current_scope.teams)
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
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

      <div id="filters" class="flex flex-wrap items-center gap-2">
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/?#{params(key, @team)}"}
          >
            {label}
          </.pill>
        </.pill_group>
        <.pill_group :if={@teams != []}>
          <.pill
            :for={team <- [nil | @teams]}
            active={team == @team}
            patch={~p"/?#{params(@range, team)}"}
          >
            {team || "All teams"}
          </.pill>
        </.pill_group>
      </div>

      <Leverage.report report={@report} />

      <.card id="by-team" title="By team">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Team</.th>
                <.th numeric>Delivered</.th>
                <.th numeric>Human hours</.th>
                <.th numeric>Per hour</.th>
                <.th numeric>Spend, USD</.th>
                <.th numeric>Per change, USD</.th>
                <.th numeric>Survival</.th>
                <.th numeric>Follow-up commits</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={t <- @overview.teams}
                id={"by-team-#{t.team || "none"}"}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4 text-sm">{t.team || "no team.name"}</td>
                <td
                  :if={t[:withheld]}
                  colspan="7"
                  class="py-2.5 text-right text-muted-foreground"
                >
                  {Geared.Analytics.Privacy.too_few()}
                </td>
                <td :if={!t[:withheld]} class="py-2.5 pr-4 text-right tabular-nums">
                  {t.deliveries}
                </td>
                <td :if={!t[:withheld]} class="py-2.5 pr-4 text-right tabular-nums">
                  {dash(t.human_hours > 0 && Float.round(t.human_hours, 1))}
                </td>
                <td :if={!t[:withheld]} class="py-2.5 pr-4 text-right tabular-nums">
                  {dash(t.ratio && Float.round(t.ratio, 1))}
                </td>
                <td :if={!t[:withheld]} class="py-2.5 pr-4 text-right tabular-nums">
                  {if t.spend > 0, do: usd(t.spend), else: "–"}
                </td>
                <td :if={!t[:withheld]} class="py-2.5 pr-4 text-right tabular-nums">
                  {if t.spend_per_delivery, do: usd(t.spend_per_delivery), else: "–"}
                </td>
                <td :if={!t[:withheld]} class="py-2.5 pr-4 text-right tabular-nums">
                  {pct(t.survival)}
                </td>
                <td :if={!t[:withheld]} class="py-2.5 text-right tabular-nums">{pct(t.rework)}</td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@overview.teams == []} />
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          A delivery is an agent pull request merged in the period, or an agent commit that reached the default branch in the period without a pull request. Human hours are the time inside each turn until 15 minutes after the last human action, and the wait after the turn, merged over the parallel sessions of each person. A wait of more than 15 minutes is time away. Spend per change divides all agent spend by the deliveries, so work that did not ship counts too. A team with fewer than {Geared.Analytics.Privacy.min_group_size()} people in the period shows no numbers. "Other teams" combines these teams when they have enough people together.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp params(range, team),
    do: %{range: range, team: team} |> Map.reject(fn {_, v} -> is_nil(v) end)

  defp dash(v) when v in [nil, false], do: "–"
  defp dash(v), do: v

  defp pct(nil), do: "–"
  defp pct(share), do: "#{round(share * 100)}%"
end
