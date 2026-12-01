defmodule GearedWeb.AttentionLive do
  @moduledoc """
  Where do people spend their time with the agents? The page follows the page anatomy of
  `docs/vision.md`: the human time with its change, the flow of the human
  hours (`Geared.Analytics.AttentionFlow`), the prompts and waits
  (`Geared.Analytics.Attention`), and the agent work of each person as the
  rows. The reverted or failed share by the share of continue or retry
  prompts is on the practices page. A member sees no row of another person.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics
  alias Geared.Analytics.{AttentionFlow, Timing, TurnClasses}
  alias GearedWeb.{Answers, Metrics, PageAnswer, Supervision, Table, Viz}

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

    # The flow, the prompts and waits and the previous window load while
    # the overview loads.
    flow = Task.async(fn -> AttentionFlow.flow(filters) end)
    attention = Task.async(fn -> Analytics.attention(filters) end)
    previous = Task.async(fn -> PageAnswer.previous(filters, &Analytics.overview(&1).total) end)
    overview = Analytics.overview(filters)
    previous = Task.await(previous, :infinity)
    human_hours = overview.total.human_hours

    assign(socket,
      answer: Answers.attention(human_hours, previous && previous.human_hours, range, filters),
      compared: previous != nil,
      autonomous_deliveries: overview.total.autonomous_deliveries,
      load_rows:
        if(all?,
          do: load_rows(Analytics.supervision(filters), DateRange.query(range), teams?),
          else: []
        ),
      flow: Task.await(flow, :infinity),
      attention: Task.await(attention, :infinity),
      synced: GearedWeb.Freshness.pull_requests()
    )
  end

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
            Approving: {@attention.approvals} approvals by hand. The agents waited {hours(
              @attention.permission_wait_hours
            )} for permission decisions, measured for {@attention.permission_waits} of {@attention.permission_prompts} prompts. A prompt stops the agent inside a turn, so this time is in Agent running, not in the waits after a turn.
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

      <.card id="attention" title="Prompts and waits">
        <.rows rows={[
          {"Prompts", "#{@attention.prompts}", nil, nil},
          {"Short prompts (under #{Timing.short_threshold()} characters)",
           "#{@attention.short_prompts}", share_label(@attention.short_prompts, @attention.prompts),
           nil},
          {Metrics.name(:approvals_by_hand), "#{@attention.approvals}",
           if(@attention.approvals_per_session,
             do: "#{Float.round(@attention.approvals_per_session, 1)} / session"
           ), nil},
          {"Agent waiting for a reply",
           if(@attention.waits > 0,
             do: "#{Float.round(@attention.wait_hours, 1)} h",
             else: "–"
           ),
           if(@attention.median_wait_seconds,
             do: "median #{duration(@attention.median_wait_seconds)}"
           ), nil},
          {"Agent waiting for a permission decision",
           if(@attention.permission_waits > 0,
             do: "#{Float.round(@attention.permission_wait_hours, 1)} h",
             else: "–"
           ),
           if(@attention.median_permission_wait_seconds,
             do: "median #{duration(@attention.median_permission_wait_seconds)}"
           ), nil}
        ]} />
        <.how id="human-attention-how">
          <p>
            A short prompt such as "continue" is a push to an agent that stopped. Waiting for a reply is the time from the end of a turn to the next human prompt or the end of the session. A wait of more than 15 minutes is time away, so it does not count.
          </p>
          <p id="permission-wait-note">
            Waiting for a permission decision is the time from a permission prompt to the decision by hand, inside a turn. It is not part of the wait for a reply. {@attention.permission_waits} of {@attention.permission_prompts} prompts have a wait time. The others miss the PermissionRequest hook or the OpenTelemetry decision.
          </p>
        </.how>
      </.card>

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

  defp hours(h), do: Metrics.format(:human_hours, h)
end
