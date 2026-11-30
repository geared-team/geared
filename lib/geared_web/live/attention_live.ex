defmodule GearedWeb.AttentionLive do
  @moduledoc """
  Where does human attention go? The page follows the page anatomy of
  `docs/vision.md`: the human time with its change, then the flow of the
  human hours (`Geared.Analytics.AttentionFlow`), the time of day of agents
  and people, the session modes, human attention and the work types
  (`GearedWeb.Leverage.attention_cards/1`), the turn classes, the active
  time that the agents report, and the supervision load of each person as
  the rows. The cards after the flow load after it, so the page is not
  slower. A member sees no row of another person.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics
  alias Geared.Analytics.{AttentionFlow, Health, TurnClasses}
  alias GearedWeb.{Answers, Leverage, Metrics, PageAnswer, Supervision, Table, Viz}

  @class_groups [
    {"steering", "var(--chart-2)"},
    {"relay", "var(--chart-1)"},
    {"neutral", "var(--muted-foreground)"},
    {"excluded", "var(--chart-3)"}
  ]

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, class_groups: @class_groups)}

  @doc "The columns of the CSV export of the supervision load, one row for each person."
  def columns do
    [
      %{key: nil, label: "Person", numeric: false, csv: & &1.person},
      %{key: nil, label: "Team", numeric: false, csv: & &1.team},
      %{key: nil, label: "Parallel sessions, median peak", numeric: true, csv: & &1.median_peak},
      %{key: nil, label: "Parallel sessions, highest peak", numeric: true, csv: & &1.max_peak},
      %{key: nil, label: "Agent hours", numeric: true, csv: & &1.agent_hours},
      %{key: nil, label: "Human hours", numeric: true, csv: & &1.human_hours},
      %{key: nil, label: "Keyboard hours", numeric: true, csv: & &1.keyboard_hours},
      %{key: nil, label: "Agents waiting (hours)", numeric: true, csv: & &1.wait_hours},
      %{key: nil, label: "Short prompts per agent hour", numeric: true, csv: & &1.short_per_hour},
      %{key: nil, label: "Approvals per agent hour", numeric: true, csv: & &1.approvals_per_hour},
      %{key: nil, label: "Sessions after hours", numeric: true, csv: & &1.after_hours},
      %{key: nil, label: "Sessions", numeric: true, csv: & &1.sessions},
      %{key: nil, label: "Long days", numeric: true, csv: & &1.long_days},
      %{key: nil, label: "Days", numeric: true, csv: & &1.days}
    ]
  end

  @doc "The supervision load of each person, for the CSV export. A member gets no rows."
  def export(range, %{visible: :all} = access, _params),
    do: {:ok, "supervision", columns(), Analytics.supervision(DateRange.filters(range, access))}

  def export(_range, _access, _params), do: :error

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  defp load(socket) do
    %{range: range, access: access, teams?: teams?} = socket.assigns
    filters = DateRange.filters(range, access)
    all? = access.visible == :all

    # The flow and the previous window load while the overview loads.
    flow = Task.async(fn -> AttentionFlow.flow(filters) end)
    previous = Task.async(fn -> PageAnswer.previous(filters, &Analytics.overview(&1).total) end)
    overview = Analytics.overview(filters)
    previous = Task.await(previous, :infinity)
    turn_mix = Analytics.turn_mix(filters)
    human_hours = overview.total.human_hours

    socket
    |> assign(
      answer: Answers.attention(human_hours, previous && previous.human_hours, range, filters),
      compared: previous != nil,
      autonomous_deliveries: overview.total.autonomous_deliveries,
      approvals: Analytics.Permissions.approvals_by_hand(filters),
      measures: Analytics.measures(filters),
      turn_mix: turn_mix,
      turn_rows: if(teams?, do: turn_mix, else: everyone_turns(turn_mix)),
      load_rows:
        if(all?,
          do: load_rows(Analytics.supervision(filters), DateRange.query(range), teams?),
          else: []
        ),
      flow: Task.await(flow, :infinity),
      synced: GearedWeb.Freshness.pull_requests()
    )
    |> assign_async(:cards, fn ->
      {:ok, %{cards: Leverage.attention_data(filters, overview.total)}}
    end)
    |> assign_async(:calendar, fn ->
      {:ok, %{calendar: Analytics.ActivityCalendar.calendar(filters)}}
    end)
    |> assign_async(:prompt_gap, fn ->
      {:ok, %{prompt_gap: if(unclassified?(turn_mix), do: Health.gap(filters, :prompt_features))}}
    end)
  end

  # No turn has a class that needs the prompt features.
  defp unclassified?(turn_mix),
    do:
      Enum.all?(turn_mix, &(&1.turns == &1.classes["unclassified"] + &1.classes["agent_started"]))

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Attention">
        Where does human attention go?
        <:actions>
          <.button id="labels-link" navigate={~p"/labels"} variant="ghost">
            <.icon name="hero-tag-micro" class="size-4" /> Label your turns
          </.button>
        </:actions>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <PageAnswer.answer range={@range} compared={@compared} synced={@synced}>
        {@answer}
      </PageAnswer.answer>

      <.card id="attention-flow" title="Human hours">
        <p id="attention-total" class="text-sm">
          <span class="font-semibold tabular-nums">{hours(@flow.chart.total)}</span>
          of human attention in the flow.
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
            waste="Reverted or failed"
          />
          <.empty :if={@flow.chart.total == 0}>No human hours in this period.</.empty>
        </div>
        <p class="mt-2 text-xs text-muted-foreground">
          Agent running: the time inside a turn, while the agent works, until 15 minutes after the last human action in the turn. A human action is the prompt, a decision by hand or an interrupt. A person can leave the desk during a turn, so this value can still be too high. Steering, relaying and other: the wait after a turn, up to 15 minutes, goes to the human action that ends it. The wait includes the time that the person reads and checks the agent output. Steering is a plan, a correction, an answer or an instruction. Relaying is a continue, a retry or an error paste. Geared finds relaying from the shape of the prompt, so it is a heuristic. Other is a housekeeping or unclassified prompt, or the end of the session. A wait at the end of the period goes to the class of its prompt after the period. A wait before a prompt that an agent started is not human time. When a person works in parallel sessions, each instant goes to the highest activity in the order steering, relaying, other, agent running, split evenly across the sessions with that activity. The even split is a guess. So no hour counts twice, and each column adds up to the human hours. The hours of a delivered session split evenly across its deliveries: deliveries that lasted, and deliveries that were reverted or failed by the rule of their repository. A flow with fewer than {TurnClasses.min_turns()} classified human turns is low confidence.
        </p>
      </.card>

      <.card id="activity-calendar" title="When agents and people work">
        <.async_result :let={calendar} assign={@calendar}>
          <:loading><.loading_card /></:loading>
          <GearedWeb.CostViz.calendar id="calendar" calendar={calendar} />
        </.async_result>
        <p class="mt-2 text-xs text-muted-foreground">
          Hours of the range in the {Analytics.timezone()} time zone, with human steering as the waits before prompts.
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

      <div class="grid gap-3 lg:grid-cols-3">
        <.card
          id="turn-classes"
          title={"Turn classes#{if @teams?, do: " by team"}"}
          class="lg:col-span-2"
        >
          <div class="overflow-x-auto">
            <table class="w-full text-sm">
              <thead>
                <tr>
                  <.th :if={@teams?}>Team</.th>
                  <.th numeric>Turns</.th>
                  <.th numeric>Agent prompts</.th>
                  <.th>Mix</.th>
                  <.th :for={{_, label, _} <- TurnClasses.classes()} numeric>{label}</.th>
                </tr>
              </thead>
              <tbody class="text-xs">
                <tr
                  :for={t <- @turn_rows}
                  id={"turn-classes-#{t.team || "none"}"}
                  class="border-t border-border"
                >
                  <td :if={@teams?} class="py-2.5 pr-4 text-sm">{t.team || "no team.name"}</td>
                  <td class="py-2.5 pr-4 text-right tabular-nums">
                    {t.turns}
                    <.low_confidence
                      :if={t.turns < TurnClasses.min_turns()}
                      id={"turn-classes-#{t.team || "none"}-low-confidence"}
                      n={t.turns}
                      unit="turns"
                    />
                  </td>
                  <td class="py-2.5 pr-4 text-right tabular-nums">{t.agent_prompts}</td>
                  <td class="py-2.5 pr-4">
                    <div class="flex h-2 w-32 overflow-hidden rounded-full bg-muted">
                      <div
                        :for={{group, color} <- @class_groups}
                        title={String.capitalize(group)}
                        class="h-full transition-[width] duration-300"
                        style={"width: #{group_share(t, group)}%; background: #{color}"}
                      />
                    </div>
                  </td>
                  <td
                    :for={{class, _, _} <- TurnClasses.classes()}
                    class={[
                      "py-2.5 pr-4 text-right tabular-nums",
                      class == "unclassified" && "font-semibold"
                    ]}
                  >
                    {share_label(t.classes[class], t.turns)}
                  </td>
                </tr>
              </tbody>
            </table>
            <.empty :if={@turn_mix == []} />
            <.async_result :let={gap} assign={@prompt_gap}>
              <GearedWeb.HealthLive.gap id="turn-classes-gap" signal={:prompt_features} gap={gap} />
            </.async_result>
          </div>
          <p class="mt-3 text-xs text-muted-foreground">
            How people work with agents, as a description and not a score. Fixed rules (version {TurnClasses.version()}) give each human turn of an interactive session one class. The groups are steering (plan, correction, answer, instruct), relay (continue, retry, error paste), neutral (housekeeping, unclassified) and excluded (agent-started). Agent prompts are hand-backs of subagents and task notifications inside the turns. They are not in the shares. The client sends features of each prompt, never its text. A turn without the features, for example from an older client, is unclassified. No study validates these rules yet. A row with fewer than {TurnClasses.min_turns()} turns is low confidence. The card shows no person.
          </p>
        </.card>

        <.card id="active-time" title="Active time">
          <.rows rows={[
            {"Keyboard", duration(@measures["human_seconds"]), nil, nil},
            {"Agent", duration(@measures["agent_seconds"]), nil, nil}
          ]} />
          <p class="mt-3 text-xs text-muted-foreground">
            Claude Code reports both. Keyboard time is the time a person types. It is not the {String.downcase(
              Metrics.name(:human_hours)
            )} of the answer above. Codex reports agent turn time only. Imported transcripts have neither.
          </p>
        </.card>
      </div>

      <.card id="relay-slip" title={"#{Metrics.name(:escape_rate)} by relay share"}>
        <.empty :if={@flow.bands == []}>No delivered sessions with turns in this period.</.empty>
        <table :if={@flow.bands != []} class="w-full text-sm">
          <thead>
            <tr>
              <.th>Relay share of the session</.th>
              <.th numeric>Deliveries</.th>
              <.th numeric>{Metrics.name(:escape_rate)}</.th>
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
              <td class="py-2 text-right tabular-nums">{Metrics.format(:escape_rate, b.escape)}</td>
            </tr>
          </tbody>
        </table>
        <p class="mt-3 text-xs text-muted-foreground">
          The delivered sessions with turns in this period, by the share of relay turns in their steering and relay turns. {Metrics.label(
            :escape_rate
          )}. This is a correlation, not a cause: a session with many relay turns can also be a harder task. A band with fewer than {TurnClasses.min_turns()} turns is low confidence.
        </p>
      </.card>

      <.card :if={@access.visible == :all} id="supervision" title="Supervision load">
        <div :if={@load_rows != []} class="mb-3">
          <Table.tools
            for="supervision-table"
            export="supervision"
            range={@range}
            total={Enum.count(@load_rows, fn {_, _, total?, _} -> not total? end)}
          />
        </div>
        <Supervision.table
          id="supervision-table"
          first={if @teams?, do: "Team and person", else: "Person"}
          rows={@load_rows}
        />
        <.empty :if={@load_rows == []} />
        <Supervision.note />
      </.card>
    </Layouts.app>
    """
  end

  defp loading_card(assigns) do
    ~H"""
    <p class="py-10 text-center text-sm text-muted-foreground">Loading the data...</p>
    """
  end

  # With teams, a total row for each team, then a row for each of its
  # people. Without teams, a row for each person.
  defp load_rows(load, range_query, true) do
    teams = Analytics.supervision_teams(load)

    Enum.flat_map(teams, fn t ->
      [{t.team || "no team.name", nil, true, t}] ++
        person_rows(Enum.filter(load, &(&1.team == t.team)), range_query)
    end)
  end

  defp load_rows(load, range_query, false), do: person_rows(load, range_query)

  defp person_rows(rows, range_query) do
    for r <- rows,
        do: {r.person || "unknown", r.person && ~p"/people/#{r.person}?#{range_query}", false, r}
  end

  # The turn classes of all teams as one row. Each turn belongs to one
  # team, so the counts add up.
  defp everyone_turns([]), do: []

  defp everyone_turns(rows) do
    [
      %{
        team: nil,
        turns: Enum.sum_by(rows, & &1.turns),
        agent_prompts: Enum.sum_by(rows, & &1.agent_prompts),
        classes: Enum.reduce(rows, %{}, &Map.merge(&2, &1.classes, fn _k, a, b -> a + b end))
      }
    ]
  end

  defp group_share(t, group) do
    for({class, _, ^group} <- TurnClasses.classes(), do: t.classes[class])
    |> Enum.sum()
    |> share(t.turns)
  end

  defp hours(h), do: Metrics.format(:human_hours, h)
end
