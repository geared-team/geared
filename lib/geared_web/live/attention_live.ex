defmodule GearedWeb.AttentionLive do
  @moduledoc """
  Where do people spend their time with the agents? The page follows the page anatomy of
  `docs/vision.md`: the human time with its change, the flow of the human
  hours (`Geared.Analytics.AttentionFlow`), the prompts and waits
  (`Geared.Analytics.Attention`), and the agent work of each person as the
  rows. A member sees no row of another person.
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

      <GearedWeb.ChartLinks.explore section={:attention} range={@range} access={@access} />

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
          />
          <.empty :if={@flow.chart.total == 0} range={@range}>No human hours in this period.</.empty>
        </div>
        <.how id="attention-how">
          <p id="attention-approvals">
            Approving: {@attention.approvals} approvals by hand. A permission prompt stops the agent inside a turn, so its wait is in Agent running, not in the waits after a turn. The
            <.link navigate={Filters.path(@range, @access, "/permissions")} class="underline">
              Permissions page
            </.link>
            shows the waits.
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
          <div id="attention-classes" class="space-y-2">
            <p class="font-semibold text-foreground">How Geared finds the activity of a prompt</p>
            <p>
              Geared never reads the prompt text. The client sends only the shape of each prompt: the length of the text that the person typed, how much of it is a paste, a short acknowledgement such as "continue", "yes" or "retry", plan mode, and how the turn before ended. The first rule that matches gives the activity:
            </p>
            <ul class="list-disc space-y-1 pl-5">
              <li>
                {AttentionFlow.activity_label("steering")}: plan mode, a correction after an interrupt or a rejection, a short answer to a question of the agent, or 20 or more typed characters.
              </li>
              <li>
                {AttentionFlow.activity_label("relaying")}: only "continue" or "yes" after a finished turn, a retry, or a pasted error with almost no typed text.
              </li>
              <li>
                Other: a session command such as /compact or /clear, or a prompt that no rule matches. A turn with a missing value, for example from an older client, is always Other and never a wrong activity.
              </li>
              <li>
                Started by an agent: a cron, a subagent or a prompt from another session. It is not human time.
              </li>
            </ul>
            <p class="font-semibold text-foreground">How Geared gives the time to an activity</p>
            <ul class="list-disc space-y-1 pl-5">
              <li>
                Agent running: the time inside a turn, while the agent works, until 15 minutes after the last human action in the turn. A human action is the prompt, a decision by hand or an interrupt. After 15 minutes the person has probably left, but a person can also leave earlier, so this value can still be too high.
              </li>
              <li>
                The wait after a turn, up to 15 minutes, goes to the activity of the next prompt. The wait includes the time that the person reads and checks the agent output. Example: a person reads for 4 minutes and then types "continue". These 4 minutes are {String.downcase(
                  AttentionFlow.activity_label("relaying")
                )}. With a new instruction, they are {String.downcase(
                  AttentionFlow.activity_label("steering")
                )}.
              </li>
              <li>
                A wait that the end of the session closes is Other. A wait at the end of the period goes to the activity of its prompt after the period.
              </li>
              <li>
                Parallel sessions: each instant goes to the highest activity in the order {String.downcase(
                  AttentionFlow.activity_label("steering")
                )}, {String.downcase(AttentionFlow.activity_label("relaying"))}, other, agent running. The sessions with that activity share the instant evenly. The even split is a guess. So no hour counts twice, and each column adds up to the human hours.
              </li>
            </ul>
            <p>
              The rules use the shape of the prompt, so they are a heuristic. No study validates them yet. A flow with fewer than {TurnClasses.min_turns()} classified human turns is low confidence. Geared applies the rules when the page loads, so a change of a rule also changes all the earlier data. You can label your own turns on the
              <.link navigate={~p"/labels"} class="underline">Labels page</.link>
              to check the rules.
            </p>
          </div>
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
           ), nil, Filters.path(@range, @access, "/permissions")},
          {"Agent waiting for a reply",
           if(@attention.waits > 0,
             do: "#{Float.round(@attention.wait_hours, 1)} h",
             else: "–"
           ),
           if(@attention.median_wait_seconds,
             do: "median #{duration(@attention.median_wait_seconds)}"
           ), nil}
        ]} />
        <.how id="human-attention-how">
          <p>
            A short prompt such as "continue" is a push to an agent that stopped. Waiting for a reply is the time from the end of a turn to the next human prompt or the end of the session. A wait of more than 15 minutes is time away, so it does not count.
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
        <.empty :if={@load_rows == []} range={@range} />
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
