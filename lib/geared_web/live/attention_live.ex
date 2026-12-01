defmodule GearedWeb.AttentionLive do
  @moduledoc """
  Where do people spend their time with the agents? The page follows the page anatomy of
  `docs/vision.md`: the human time with its change, then the flow of the
  human hours (`Geared.Analytics.AttentionFlow`), the time of day of agents
  and people, the session modes, human attention and the work types
  (`GearedWeb.Leverage.attention_cards/1`), the prompt types
  (`Geared.Analytics.TurnClasses`), the active time that the agents
  report, and the agent work of each person as the rows. The reverted or
  failed share by the share of continue or retry prompts is on the
  practices page. The cards after the flow load after it, so the page is not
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

  @doc "The columns of the CSV export of the agent work of each person, one row for each person."
  def columns do
    [
      %{key: nil, label: "Person", numeric: false, csv: & &1.person},
      %{key: nil, label: "Team", numeric: false, csv: & &1.team},
      %{
        key: nil,
        label: "Sessions at the same time, usual day",
        numeric: true,
        csv: & &1.median_peak
      },
      %{
        key: nil,
        label: "Sessions at the same time, busiest day",
        numeric: true,
        csv: & &1.max_peak
      },
      %{key: nil, label: "Agent hours", numeric: true, csv: & &1.agent_hours},
      %{key: nil, label: "Human hours", numeric: true, csv: & &1.human_hours},
      %{key: nil, label: "Typing hours", numeric: true, csv: & &1.keyboard_hours},
      %{
        key: nil,
        label: "Agent waiting for a reply (hours)",
        numeric: true,
        csv: & &1.wait_hours
      },
      %{key: nil, label: "Short prompts per agent hour", numeric: true, csv: & &1.short_per_hour},
      %{key: nil, label: "Approvals per agent hour", numeric: true, csv: & &1.approvals_per_hour},
      %{key: nil, label: "Sessions after hours", numeric: true, csv: & &1.after_hours},
      %{key: nil, label: "Sessions", numeric: true, csv: & &1.sessions},
      %{key: nil, label: "Long days", numeric: true, csv: & &1.long_days},
      %{key: nil, label: "Days", numeric: true, csv: & &1.days}
    ]
  end

  @doc "The agent work of each person, for the CSV export. A member gets no rows."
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
      permission_waits: Analytics.Permissions.waits(filters),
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
      <.page_header>
        Attention
        <:line>Where do people spend their time with the agents?</:line>
        <:actions>
          <.button id="labels-link" navigate={~p"/labels?#{DateRange.query(@range)}"} variant="ghost">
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
          of human time in the flow.
          <.low_confidence
            :if={@flow.turns < TurnClasses.min_turns()}
            id="attention-low-confidence"
            n={@flow.turns}
            unit="turns"
          />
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
        <.how id="attention-how">
          <p id="attention-approvals">
            Approving: {@approvals} approvals by hand. The agents waited {hours(
              @permission_waits.wait_seconds / 3600
            )} for permission decisions, measured for {@permission_waits.waited} of {@permission_waits.prompts} prompts. A prompt stops the agent inside a turn, so this time is in Agent running, not in the waits after a turn.
          </p>

          <p id="attention-band">
            With a limit of 5 minutes: {hours(@flow.band[300])}. With a limit of 30 minutes: {hours(
              @flow.band[1800]
            )}. No study gives one correct limit, so these values show how much the limit of 15 minutes changes the result.
          </p>
          <p id="attention-uncapped">
            Agent running without the limit: at most {hours(@flow.uncapped_hours)}. This upper bound counts all the time inside the turns, also when nobody acted for more than 15 minutes.
          </p>
          <p
            :if={@flow.waits.flagged > 0}
            id="attention-idle"
          >
            {round(@flow.waits.idle / @flow.waits.flagged * 100)}% of the {@flow.waits.flagged} counted waits in Claude Code sessions with hooks had an idle_prompt notification. Claude Code sends it after about 60 seconds without typing, so in these waits the person was away from the terminal for at least 60 seconds.
          </p>
          <p id="attention-autonomous">
            Not in this flow: autonomous sessions, with {@autonomous_deliveries} delivered changes{if @flow.autonomous_hours >
                                                                                                        0,
                                                                                                      do:
                                                                                                        " and #{hours(@flow.autonomous_hours)} of agent time in their turns"}. They use no human hours.
          </p>
          <p>
            Agent running: the time inside a turn, while the agent works, until 15 minutes after the last human action in the turn. A human action is the prompt, a decision by hand or an interrupt. A person can leave the desk during a turn, so this value can still be too high. {AttentionFlow.activity_label(
              "steering"
            )}, {String.downcase(AttentionFlow.activity_label("relaying"))} and other: the wait after a turn, up to 15 minutes, goes to the human action that ends it. The wait includes the time that the person reads and checks the agent output. {AttentionFlow.activity_label(
              "steering"
            )} is a plan, a correction, an answer or an instruction. {AttentionFlow.activity_label(
              "relaying"
            )} is a prompt that only says continue, asks for a retry or pastes an error. Geared finds these prompts from the shape of the prompt, so it is a heuristic. Other is a session command such as /compact, a prompt that Geared cannot classify, or the end of the session. A wait at the end of the period goes to the type of its prompt after the period. A wait before a prompt that an agent started is not human time. When a person works in parallel sessions, each instant goes to the highest activity in the order {String.downcase(
              AttentionFlow.activity_label("steering")
            )}, {String.downcase(AttentionFlow.activity_label("relaying"))}, other, agent running, split evenly across the sessions with that activity. The even split is a guess. So no hour counts twice, and each column adds up to the human hours. The hours of a delivered session split evenly across its deliveries: deliveries that lasted, and deliveries that were reverted or failed by the rule of their repository. A flow with fewer than {TurnClasses.min_turns()} classified human turns is low confidence.
          </p>
        </.how>
      </.card>

      <.card id="activity-calendar" title="When agents and people work">
        <.async_result :let={calendar} assign={@calendar}>
          <:loading><.loading_card /></:loading>
          <GearedWeb.CostViz.calendar id="calendar" calendar={calendar} />
        </.async_result>
        <p class="mt-2 text-xs text-muted-foreground">
          Hours of the range in the {Analytics.timezone()} time zone.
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
          title={"Prompt types#{if @teams?, do: " by team"}"}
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
                  <td :if={@teams?} class="py-2.5 pr-4 text-sm">{team_label(t.team)}</td>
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
                        title={TurnClasses.group_label(group)}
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
            How people work with agents, as a description and not a score.
          </p>
          <.how id="turn-classes-how">
            <p>
              Fixed rules (version {TurnClasses.version()}) give each human prompt of an interactive session one type. The groups are: {TurnClasses.group_label(
                "steering"
              )} (plan, correction, answer, instruction), {TurnClasses.group_label("relay")} (continue, retry, error paste), {TurnClasses.group_label(
                "neutral"
              )} (session command, unclassified) and {TurnClasses.group_label("excluded")}, which is not in the human time. Agent prompts are hand-backs of subagents and task notifications inside the turns. They are not in the shares. The client sends features of each prompt, never its text. A prompt without the features, for example from an older client, is unclassified. No study validates these rules yet. A row with fewer than {TurnClasses.min_turns()} turns is low confidence. The card shows no person.
            </p>
          </.how>
        </.card>

        <.card id="active-time" title="Active time">
          <.rows rows={[
            {"Typing time", duration(@measures["human_seconds"]), nil, nil},
            {Metrics.name(:agent_time), duration(@measures["agent_seconds"]), nil, nil}
          ]} />
          <p id="active-time-note" class="mt-3 text-xs text-muted-foreground">
            The time while the agent works, as the agents report it. The session time of the calendar is a different number: it also counts the waits for a person.
          </p>
          <.how id="active-time-how">
            <p>
              Claude Code reports both. Typing time is the time a person types. It is not the {String.downcase(
                Metrics.name(:human_hours)
              )} of the answer above. Codex reports agent turn time only. Imported transcripts have neither.
            </p>
          </.how>
        </.card>
      </div>

      <.card :if={@access.visible == :all} id="supervision" title="Agent work of each person">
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
        <.how id="supervision-how"><Supervision.note /></.how>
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
      [{team_label(t.team), nil, true, t}] ++
        person_rows(Enum.filter(load, &(&1.team == t.team)), range_query)
    end)
  end

  defp load_rows(load, range_query, false), do: person_rows(load, range_query)

  defp person_rows(rows, range_query) do
    for r <- rows,
        do: {r.person || "unknown", r.person && ~p"/people/#{r.person}?#{range_query}", false, r}
  end

  # The prompt types of all teams as one row. Each turn belongs to one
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
