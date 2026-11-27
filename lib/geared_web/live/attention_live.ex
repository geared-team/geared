defmodule GearedWeb.AttentionLive do
  @moduledoc """
  Where human hours go (`Geared.Analytics.AttentionFlow`): the attention
  Sankey and the Slip of the delivering sessions by their relay share.
  """

  use GearedWeb, :live_view

  alias Geared.Analytics
  alias Geared.Analytics.{AttentionFlow, Privacy}
  alias GearedWeb.Viz

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"90d", "90 days", 90}]

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, ranges: @ranges)}

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    authorize(socket, params, :team, &(&1 |> assign(range: range) |> load()))
  end

  defp load(socket) do
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()

    filters =
      Map.merge(socket.assigns.access, %{since: DateTime.add(now, -days * 86_400), until: now})

    # The flow has its own minimum group, so it loads while the overview
    # loads, and the page drops it when the overview is withheld.
    flow = Task.async(fn -> AttentionFlow.flow(filters) end)
    overview = Analytics.overview(filters)
    flow = Task.await(flow, :infinity)

    assign(socket,
      withheld: overview.withheld,
      autonomous_deliveries: overview.total.autonomous_deliveries,
      flow: if(overview.withheld, do: nil, else: flow)
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)
  def render(%{withheld: true} = assigns), do: Layouts.withheld(assigns, "/attention")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Attention">
        Where human hours go
        <:subtitle>
          Each hour of human attention, from the kind of turn to the session and its delivery. The classes of the turns describe how people work with agents. They are not a score.
        </:subtitle>
        <:actions>
          <.button id="labels-link" navigate={~p"/labels"} variant="ghost">
            <.icon name="hero-tag-micro" class="size-4" /> Label your turns
          </.button>
        </:actions>
      </.page_header>

      <div>
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/attention?#{%{range: key}}"}
          >
            {label}
          </.pill>
        </.pill_group>
      </div>

      <%= if @flow.withheld do %>
        <.card id="attention-withheld" title={too_few(@flow.withheld)}>
          <p class="text-sm">
            The classes of the turns need {Privacy.min_group_size()} people and {Privacy.min_group_turns()} human turns in the period, so they cannot point at one person. Choose a larger team or a longer period.
          </p>
        </.card>
      <% else %>
        <.card id="attention-flow" title="Human hours">
          <p id="attention-total" class="text-sm">
            <span class="font-semibold tabular-nums">{hours(@flow.chart.total)}</span>
            of human attention.
            <span id="attention-approvals">
              Approving: {@flow.approvals} approvals by hand. Geared has no time for an approval yet, so this time is in Agent running.
            </span>
          </p>
          <p id="attention-band" class="mt-1 text-sm text-muted-foreground">
            With a limit of 5 minutes: {hours(@flow.band[300])}. With a limit of 30 minutes: {hours(
              @flow.band[1800]
            )}. No study gives one correct limit, so these values show how much the limit of 15 minutes changes the result.
          </p>
          <p id="attention-uncapped" class="mt-1 text-sm text-muted-foreground">
            Agent running without the limit: at most {hours(@flow.uncapped_hours)}. This upper bound counts all the time inside the turns, also when nobody acted for more than 15 minutes.
          </p>
          <p
            :if={@flow.waits.flagged > 0}
            id="attention-idle"
            class="mt-1 text-sm text-muted-foreground"
          >
            {round(@flow.waits.idle / @flow.waits.flagged * 100)}% of the {@flow.waits.flagged} counted waits in Claude Code sessions with hooks had an idle_prompt notification. Claude Code sends it after about 60 seconds without typing, so in these waits the person was away from the terminal for at least 60 seconds.
          </p>
          <p id="attention-autonomous" class="mt-1 text-sm text-muted-foreground">
            Not in this flow: autonomous sessions, with {@autonomous_deliveries} deliveries{if @flow.autonomous_hours >
                                                                                                 0,
                                                                                               do:
                                                                                                 " and #{hours(@flow.autonomous_hours)} of agent time in their turns"}. They use no human hours.
          </p>
          <div class="mt-3">
            <Viz.sankey
              :if={@flow.chart.total > 0}
              id="attention-sankey"
              chart={@flow.chart}
              label="Human hours by activity, session and delivery"
              format={&hours/1}
              waste="Escape"
            />
            <.empty :if={@flow.chart.total == 0}>No human hours in this period.</.empty>
          </div>
          <p class="mt-2 text-xs text-muted-foreground">
            Agent running: the time inside a turn, while the agent works, until 15 minutes after the last human action in the turn. A human action is the prompt, a decision by hand or an interrupt. A person can leave the desk during a turn, so this value can still be too high. Steering, relaying and other: the wait after a turn, up to 15 minutes, goes to the human action that ends it. The wait includes the time that the person reads and checks the agent output. Steering is a plan, a correction, an answer or an instruction. Relaying is a continue, a retry or an error paste. Geared finds relaying from the shape of the prompt, so it is a heuristic. Other is a housekeeping or unclassified prompt, or the end of the session. A wait at the end of the period goes to the class of its prompt after the period. A wait before a prompt that an agent started is not human time. When a person works in parallel sessions, each instant goes to the highest activity in the order steering, relaying, other, agent running, split evenly across the sessions with that activity. The even split is a guess. So no hour counts twice, and each column adds up to the human hours. The hours of a delivered session split evenly across its deliveries, clean or escaped by the escape rule of their repository.
          </p>
        </.card>

        <.card id="relay-slip" title="Slip by relay share">
          <%= cond do %>
            <% @flow.bands == [] -> %>
              <.empty>No delivered sessions with turns in this period.</.empty>
            <% hd(@flow.bands).withheld -> %>
              <p id="relay-slip-withheld" class="text-sm">
                {too_few(hd(@flow.bands).withheld)} in a band. Geared shows no band, so no band can come from the others.
              </p>
            <% true -> %>
              <table class="w-full text-sm">
                <thead>
                  <tr>
                    <.th>Relay share of the session</.th>
                    <.th numeric>Deliveries</.th>
                    <.th numeric>Escape rate</.th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={b <- @flow.bands} id={"band-#{b.band}"} class="border-t border-border">
                    <td class="py-2 pr-4">{b.label}</td>
                    <td class="py-2 pr-4 text-right tabular-nums">{b.deliveries}</td>
                    <td class="py-2 text-right tabular-nums">{round(b.escape * 100)}%</td>
                  </tr>
                </tbody>
              </table>
          <% end %>
          <p class="mt-3 text-xs text-muted-foreground">
            The delivered sessions with turns in this period, by the share of relay turns in their steering and relay turns. This is a correlation, not a cause: a session with many relay turns can also be a harder task. Each band needs {Privacy.min_group_size()} people and {Privacy.min_group_turns()} turns.
          </p>
        </.card>
      <% end %>
    </Layouts.app>
    """
  end

  defp too_few(:people), do: Privacy.too_few()
  defp too_few(:turns), do: "Fewer than #{Privacy.min_group_turns()} turns"

  defp hours(h) when h < 10, do: "#{Float.round(h * 1.0, 1)} h"
  defp hours(h), do: "#{round(h)} h"
end
