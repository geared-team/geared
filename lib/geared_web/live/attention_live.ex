defmodule GearedWeb.AttentionLive do
  @moduledoc """
  Where human hours go (`Geared.Analytics.AttentionFlow`): the attention
  Sankey, the Slip of the delivering sessions by their relay share, and
  the cards that moved here from the home page: the session modes, human
  attention and the work types (`GearedWeb.Leverage.attention_cards/1`).
  They load after the flow, so the page is not slower.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics
  alias Geared.Analytics.{AttentionFlow, TurnClasses}
  alias GearedWeb.{Leverage, Viz}

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  defp load(socket) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)

    # The flow loads while the overview loads.
    flow = Task.async(fn -> AttentionFlow.flow(filters) end)
    overview = Analytics.overview(filters)

    socket
    |> assign(
      autonomous_deliveries: overview.total.autonomous_deliveries,
      approvals: Analytics.Permissions.approvals_by_hand(filters),
      flow: Task.await(flow, :infinity),
      synced: GearedWeb.Freshness.pull_requests()
    )
    |> assign_async(:cards, fn ->
      {:ok, %{cards: Leverage.attention_data(filters, overview.total)}}
    end)
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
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

      <Filters.bar range={@range} access={@access} teams={@known_teams} />
      <GearedWeb.Freshness.pull_requests_line id="pull-requests-synced" data={@synced} />

      <.card id="attention-flow" title="Human hours">
        <p id="attention-total" class="text-sm">
          <span class="font-semibold tabular-nums">{hours(@flow.chart.total)}</span>
          of human attention.
          <.low_confidence
            :if={@flow.turns < TurnClasses.min_turns()}
            id="attention-low-confidence"
            n={@flow.turns}
            unit="turns"
          />
          <span id="attention-approvals">
            Approving: {@approvals} approvals by hand. Geared has no time for an approval yet, so this time is in Agent running.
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
          Agent running: the time inside a turn, while the agent works, until 15 minutes after the last human action in the turn. A human action is the prompt, a decision by hand or an interrupt. A person can leave the desk during a turn, so this value can still be too high. Steering, relaying and other: the wait after a turn, up to 15 minutes, goes to the human action that ends it. The wait includes the time that the person reads and checks the agent output. Steering is a plan, a correction, an answer or an instruction. Relaying is a continue, a retry or an error paste. Geared finds relaying from the shape of the prompt, so it is a heuristic. Other is a housekeeping or unclassified prompt, or the end of the session. A wait at the end of the period goes to the class of its prompt after the period. A wait before a prompt that an agent started is not human time. When a person works in parallel sessions, each instant goes to the highest activity in the order steering, relaying, other, agent running, split evenly across the sessions with that activity. The even split is a guess. So no hour counts twice, and each column adds up to the human hours. The hours of a delivered session split evenly across its deliveries, clean or escaped by the escape rule of their repository. A flow with fewer than {TurnClasses.min_turns()} classified human turns is low confidence.
        </p>
      </.card>

      <.async_result :let={cards} assign={@cards}>
        <:loading>
          <div id="attention-cards-loading" class="py-6 text-center text-sm text-muted-foreground">
            Loading the cards...
          </div>
        </:loading>
        <Leverage.attention_cards
          attention={cards.attention}
          work_types={cards.work_types}
          modes={cards.modes}
          link={false}
        />
      </.async_result>

      <.card id="relay-slip" title="Slip by relay share">
        <.empty :if={@flow.bands == []}>No delivered sessions with turns in this period.</.empty>
        <table :if={@flow.bands != []} class="w-full text-sm">
          <thead>
            <tr>
              <.th>Relay share of the session</.th>
              <.th numeric>Deliveries</.th>
              <.th numeric>Escape rate</.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={b <- @flow.bands} id={"band-#{b.band}"} class="border-t border-border">
              <td class="py-2 pr-4">
                {b.label}
                <.low_confidence
                  :if={b.turns < TurnClasses.min_turns()}
                  id={"band-#{b.band}-low-confidence"}
                  n={b.turns}
                  unit="turns"
                />
              </td>
              <td class="py-2 pr-4 text-right tabular-nums">{b.deliveries}</td>
              <td class="py-2 text-right tabular-nums">{round(b.escape * 100)}%</td>
            </tr>
          </tbody>
        </table>
        <p class="mt-3 text-xs text-muted-foreground">
          The delivered sessions with turns in this period, by the share of relay turns in their steering and relay turns. This is a correlation, not a cause: a session with many relay turns can also be a harder task. A band with fewer than {TurnClasses.min_turns()} turns is low confidence.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp hours(h) when h < 10, do: "#{Float.round(h * 1.0, 1)} h"
  defp hours(h), do: "#{round(h)} h"
end
