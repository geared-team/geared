defmodule GearedWeb.PeopleLive do
  @moduledoc """
  Every person of the org: the ratios of each person, adoption, seats and
  the supervision load. The fleet view (`view=team`) has the agent fleet.
  The team cards show only when the org uses teams. Only a lead or an admin opens the
  page: a member goes to their own person page. The table sorts by name
  until the viewer picks a column, so the page does not open on a rank.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Accounts, Activity, Analytics, Seats}
  alias Geared.Analytics.{Drivers, Health, TurnClasses}
  alias Geared.Analytics.{People, Practices, Profile, Stages}
  alias GearedWeb.{Charts, PeopleSections, PeopleViz, StatViz, Supervision, Table, Viz}

  @class_groups [
    {"steering", "var(--chart-2)"},
    {"relay", "var(--chart-1)"},
    {"neutral", "var(--muted-foreground)"},
    {"excluded", "var(--chart-3)"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, class_groups: @class_groups)}
  end

  @doc """
  The columns of the CSV export of the people table, with the sort keys of
  `GearedWeb.PeopleSections.sort/3`. The headers add the unit of each value.
  """
  def columns do
    [
      %{key: "person", label: "Person", numeric: false, csv: & &1.person},
      %{key: nil, label: "Team", numeric: false, csv: & &1.team},
      %{
        key: "leverage",
        label: "Changes per human hour",
        numeric: true,
        csv: & &1.ratio
      },
      %{
        key: "cost",
        label: "Cost (USD per delivery)",
        numeric: true,
        csv: & &1.spend_per_delivery
      },
      %{
        key: "slip",
        label: "Reverted or failed share (%)",
        numeric: true,
        csv: &(&1.escape && &1.escape * 100)
      },
      %{key: "size", label: "Median size (lines)", numeric: true, csv: & &1.median_size},
      %{key: "deliveries", label: "Deliveries", numeric: true, csv: & &1.deliveries},
      %{key: "hours", label: "Human hours", numeric: true, csv: & &1.human_hours},
      %{key: "spend", label: "Spend (USD)", numeric: true, csv: & &1.spend},
      %{key: "sessions", label: "Sessions", numeric: true, csv: & &1.sessions},
      %{key: nil, label: "Small sample", numeric: false, csv: &small_sample/1}
    ]
  end

  # The ratios with a star on the page.
  defp small_sample(row) do
    for({key, true} <- row.small, do: Atom.to_string(key)) |> Enum.sort() |> Enum.join(" ")
  end

  @doc "All rows of the people table for `params`, for the CSV export. A member gets no rows."
  def export(range, %{person: nil} = access, params) do
    filters = DateRange.filters(range, access)
    teams = Map.new(Analytics.people(filters).people, &{&1.person, &1.team})
    t = table(params)

    rows =
      filters
      |> People.numbers()
      |> PeopleSections.sort(t.sort, t.dir)
      |> Enum.map(&Map.put(&1, :team, teams[&1.person]))

    {:ok, "people", columns(), rows}
  end

  def export(_range, _access, _params), do: :error

  defp table(params), do: Table.params(params, columns(), {"person", "asc"})

  @impl true
  def handle_params(params, _uri, socket) do
    team = if params["team"] in [nil, ""], do: nil, else: params["team"]
    view = if params["view"] == "team", do: "team", else: "people"

    authorize(socket, params, :person, fn socket ->
      case socket.assigns.access.person do
        nil ->
          socket
          |> assign(team: team, table: table(params), view: view)
          |> assign(synced: GearedWeb.Freshness.pull_requests())
          |> load()
          |> load_parallel()

        # A member sees only their own numbers, on their person page.
        person ->
          push_navigate(socket, to: ~p"/people/#{person}")
      end
    end)
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  # The team view reads only the fleet: `session_hour_models` and
  # `session_hour_tools` have no day rows, so the fleet is slow over 90 days.
  defp load(%{assigns: %{view: "team"}} = socket) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
    bucket = if DateRange.days(socket.assigns.range) > 31, do: "week", else: "day"

    assign(socket,
      bucket: bucket,
      fleet: Profile.fleet(filters, bucket)
    )
  end

  defp load(socket) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
    # The cards of the current state (seats, adoption, the loom of the last
    # 7 days) read at the end of the window.
    now = filters.until

    # One read of the spans gives the human time of the window and of the
    # previous window to the per-person numbers and to the supervision load.
    # The per-person numbers run next to the other sections, so the page
    # waits for the slowest part, not for the sum.
    human = Task.async(fn -> People.human_seconds(filters) end)
    p = Analytics.people(filters)
    human = Task.await(human, :infinity)
    numbers = Task.async(fn -> People.numbers(filters, human) end)
    load = Analytics.supervision(filters, human[{filters.since, filters.until}])
    week = %{filters | since: DateTime.add(now, -7 * 86_400)}
    loom = Analytics.loom(week)
    numbers = Task.await(numbers, :infinity)
    turn_mix = Analytics.turn_mix(filters)
    %{sort: sort, dir: dir} = socket.assigns.table
    teams? = socket.assigns.teams?
    adoption = Analytics.adoption(filters, for(r <- p.people, r.person, do: {r.person, r.team}))

    {number_rows, table} =
      numbers |> PeopleSections.sort(sort, dir) |> Table.slice(socket.assigns.table)

    assign(socket,
      number_rows: number_rows,
      table: table,
      p: p,
      seats: Analytics.seats(filters, Seats.counts(), now),
      adoption: adoption,
      # Without teams, the by team tables have one row for everyone.
      habit_rows: if(teams?, do: adoption.teams, else: [adoption.everyone]),
      turn_rows: if(teams?, do: turn_mix, else: everyone_turns(turn_mix)),
      helpers: if(Accounts.users?(), do: Accounts.helpers(filters.teams)),
      turn_mix: turn_mix,
      load_rows: load_rows(load, DateRange.query(socket.assigns.range), teams?),
      weeks: Enum.map(p.weekly, &elem(&1, 0)),
      weekly: Map.new(p.weekly, fn {w, n} -> {{w, "people"}, n} end),
      loom_rows:
        loom
        |> Enum.sort_by(fn {person, _} -> {is_nil(person), person} end)
        |> Enum.map(fn {person, sessions} -> {short(person), sessions} end),
      loom_since: week.since,
      loom_until: now,
      person_teams: if(teams?, do: Map.new(p.people, &{&1.person, &1.team})),
      numbers: numbers
    )
    |> assign_async(:prompt_gap, fn ->
      {:ok, %{prompt_gap: if(unclassified?(turn_mix), do: Health.gap(filters, :prompt_features))}}
    end)
  end

  # No turn has a class that needs the prompt features.
  defp unclassified?(turn_mix),
    do:
      Enum.all?(turn_mix, &(&1.turns == &1.classes["unclassified"] + &1.classes["agent_started"]))

  # Team weeks for the chart of parallel sessions of the team view. It loads
  # with the range and the team, not after each ingest.
  defp load_parallel(%{assigns: %{view: "team", access: access}} = socket) do
    range = socket.assigns.range
    %{until: until} = DateRange.filters(range, access)
    rows = Drivers.team_weeks(access, max(round(DateRange.days(range) / 7), 1), until)
    points = for r <- rows, r.parallel != nil and r.leverage != nil, do: r

    assign(socket,
      parallel: points,
      parallel_trend: Drivers.trend(Enum.map(points, &{&1.parallel, &1.leverage}))
    )
  end

  defp load_parallel(socket), do: assign(socket, parallel: nil, parallel_trend: nil)

  # Escape rate bands of the dots: 0, up to 5%, up to 15% and more.
  @escape_bands [
    {0.0, "No escape"},
    {0.05, "Up to 5%"},
    {0.15, "Up to 15%"},
    {nil, "More than 15%"}
  ]

  defp escape_band(slip) do
    Enum.find_index(@escape_bands, fn {limit, _} -> is_nil(limit) or slip <= limit end)
  end

  defp parallel_points(rows) do
    for r <- rows do
      %{
        x: r.parallel,
        y: r.leverage,
        color: "var(--esc-#{escape_band(r.slip) + 1})",
        title:
          "#{r.team || "no team"}, #{Calendar.strftime(r.since, "%b %-d")} to #{Calendar.strftime(DateTime.add(r.until, -1), "%b %-d")}: #{Float.round(r.parallel, 2)} sessions, #{deliveries_per_hour(r.leverage)} per h, #{round(r.slip * 100)}% escaped"
      }
    end
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(%{view: "team"} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.top range={@range} team={@team} access={@access} teams={@known_teams} view={@view} />

      <.card id="fleet" title="Agent fleet">
        <PeopleSections.fleet fleet={@fleet} bucket={@bucket} />
      </.card>
      <.card
        :if={@parallel}
        id="parallel"
        title="Parallel sessions and changes per human hour"
        synced={@synced}
      >
        <p class="mb-2 text-sm text-muted-foreground">
          Each dot is {if @teams?, do: "one team in one week", else: "one week"}: the average number of sessions that run at the same time while a person is active, against the deliveries per human hour.
        </p>
        <div class="mb-2 flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-muted-foreground">
          <span>Reverted or failed share:</span>
          <span
            :for={{{_, label}, i} <- Enum.with_index(escape_bands())}
            class="flex items-center gap-1.5"
          >
            <span
              class="inline-block size-2.5 rounded-full"
              style={"background: var(--esc-#{i + 1})"}
            />
            {label}
          </span>
          <span :if={@parallel_trend} class="flex items-center gap-1.5">
            <span class="inline-block h-0.5 w-4 rounded" style="background: var(--accent-ink)" />
            Smoothed trend and 95% band
          </span>
        </div>
        <StatViz.scatter
          :if={@parallel != []}
          id="parallel-chart"
          label="Parallel sessions and changes per human hour by week"
          points={parallel_points(@parallel)}
          trend={@parallel_trend}
          x_label="sessions at the same time while a person is active"
          y_label="deliveries per human hour"
          x_format={&:erlang.float_to_binary(&1 * 1.0, decimals: 1)}
          y_format={&:erlang.float_to_binary(&1 * 1.0, decimals: 2)}
        />
        <p
          :if={is_nil(@parallel_trend)}
          id="parallel-not-enough"
          class="text-sm text-muted-foreground"
        >
          Not enough data for a trend: it needs {Drivers.min_trend()} team weeks with a delivery, and this view has {length(
            @parallel
          )}.
        </p>
        <p class="mt-2 text-xs text-muted-foreground">
          A session runs during its human time: from the first human action of a turn to its end, for at most 15 minutes after the last action, so a long turn stops counting, and through a wait of 15 minutes or less. Trend: local linear smoother, band from 200 bootstrap samples.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.top range={@range} team={@team} access={@access} teams={@known_teams} view={@view} />

      <div class="grid items-start gap-3 lg:grid-cols-3">
        <.stat
          id="stat-active"
          label="Active people"
          value={"#{@p.active}"}
          hint="people with at least one session in the period"
        />
        <.card id="weekly" title="Active people per week" class="lg:col-span-2">
          <Charts.stacked_columns
            id="chart-weekly"
            buckets={@weeks}
            series={[{"people", "People", "var(--chart-2)"}]}
            values={@weekly}
            format={&int/1}
            integer
            width={760}
            bucket_label={&Calendar.strftime(&1, "%b %-d")}
          />
        </.card>
      </div>

      <.card id="person-numbers" title="The numbers of each person" synced={@synced}>
        <div :if={@numbers != []} class="mb-3">
          <Table.tools
            for="person-numbers-table"
            export="people"
            range={@range}
            total={@table.total}
          />
        </div>
        <PeopleSections.numbers_table
          rows={@number_rows}
          teams={@person_teams}
          sort={@table.sort}
          dir={@table.dir}
          href={&~p"/adoption?#{Map.merge(params(@range, @team, @view), %{sort: &1, dir: &2})}"}
          range_query={DateRange.query(@range)}
        />
        <.empty :if={@numbers == []} />
        <Table.pager
          :if={@numbers != []}
          id="person-numbers-pager"
          table={@table}
          range={@range}
        />
      </.card>

      <.card id="person-map" title="Human hours and deliveries by person" synced={@synced}>
        <div class="mx-auto max-w-3xl">
          <PeopleViz.person_map id="person-map-chart" people={PeopleSections.map_points(@numbers)} />
        </div>
        <p class="mt-2 text-xs text-muted-foreground">
          Each dot is a person in the period: human hours across, deliveries of interactive sessions up. The rays show changes per human hour: a person on a steeper ray gets more changes from each hour. The color is the reverted or failed share. A ring is low confidence. The table above has the values.
        </p>
      </.card>

      <.card id="seats" title="Seats">
        <div :if={@seats != []} class="grid gap-6 lg:grid-cols-2">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Agent</.th>
                <.th numeric>Paid seats</.th>
                <.th numeric>Active, 30 days</.th>
                <.th numeric>In use</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={s <- @seats} id={"seats-#{s.agent}"} class="border-t border-border">
                <td class="py-2.5 pr-4 text-sm">{agent_label(s.agent)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{s.seats}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{s.active}</td>
                <td class={[
                  "py-2.5 text-right tabular-nums",
                  s.active < s.seats && "text-warning"
                ]}>
                  {round(s.active / s.seats * 100)}%
                </td>
              </tr>
            </tbody>
          </table>
          <div id="idle-seats">
            <p class="mb-2 text-[11px] font-semibold uppercase tracking-[0.1em] text-muted-foreground">
              No session in 30 days
            </p>
            <ul class="divide-y divide-border text-sm">
              <li
                :for={{agent, i} <- for(s <- @seats, i <- s.idle, do: {s.agent, i})}
                id={"idle-#{agent}-#{i.person}"}
                class="flex items-center gap-2 py-2"
              >
                <.link
                  navigate={~p"/people/#{i.person}?#{DateRange.query(@range)}"}
                  class="flex-1 truncate hover:text-accent-ink"
                >
                  {i.person}
                </.link>
                <span class="text-muted-foreground">{agent_label(agent)}</span>
                <span class="w-24 text-right text-xs text-muted-foreground">
                  {ago(i.last)}
                </span>
              </li>
            </ul>
            <.empty :if={Enum.all?(@seats, &(&1.idle == []))}>
              Everyone who used an agent in the {DateRange.trailing(@range, "90 days")} also used it in the {DateRange.trailing(
                @range,
                "30 days"
              )}.
            </.empty>
          </div>
        </div>
        <.empty :if={@seats == []}>
          No paid seats yet. An admin enters them on the settings page.
        </.empty>
        <p class="mt-3 text-xs text-muted-foreground">
          Seats are for the whole organization. Active people follow the team filter. Geared does not know who holds a seat, so the list shows the people who last used an agent 30 to 90 days ago. OpenCode sends no person, so it shows no active people.
        </p>
      </.card>

      <.card
        id="loom"
        title={"Session loom: #{DateRange.trailing(@range, "7 days")}"}
        synced={@synced}
      >
        <Viz.loom id="session-loom" rows={@loom_rows} since={@loom_since} until={@loom_until} />
        <p class="mt-2 text-xs text-muted-foreground">
          Each thread is a session, stacked when a person runs sessions in parallel. The color is the agent: violet for Claude Code, cyan for Codex, pink for Gemini CLI, blue for Cursor and gray for OpenCode. Ticks are commits, diamonds are links to pull requests that merged.
        </p>
      </.card>

      <.card :if={@teams?} id="by-team" title="By team">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Team</.th>
                <.th numeric>People</.th>
                <.th numeric>Sessions</.th>
                <.th numeric>Sessions per person</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={t <- @p.teams}
                id={"by-team-#{t.team || "none"}"}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4 text-sm">{t.team || "no team.name"}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{t.people}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{t.sessions}</td>
                <td class="py-2.5 text-right tabular-nums">
                  {Float.round(t.sessions / t.people, 1)}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@p.teams == []} />
        </div>
      </.card>

      <.card
        id="habit"
        title={"Adoption stages#{if @teams?, do: " by team"}: #{DateRange.trailing(@range, "#{Stages.window_days()} days")}"}
      >
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th :if={@teams?}>Team</.th>
                <.th :for={stage <- Stages.stages()} numeric>{Stages.label(stage)}</.th>
                <.th :if={@teams?} numeric>Coverage</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={t <- @habit_rows}
                id={"habit-#{t.team || "none"}"}
                class="border-t border-border"
              >
                <td :if={@teams?} class="py-2.5 pr-4 text-sm">{t.team || "no team.name"}</td>
                <td :for={stage <- Stages.stages()} class="py-2.5 pr-4 text-right tabular-nums">
                  {t.stages[stage]}
                </td>
                <td :if={@teams?} class="py-2.5 text-right tabular-nums">
                  <%= case t.coverage do %>
                    <% {covered, roster} -> %>
                      {covered} of {roster}, {round(covered / roster * 100)}%
                    <% :no_roster -> %>
                      <span class="text-muted-foreground">No roster</span>
                  <% end %>
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@habit_rows == []} />
        </div>
        <div
          :for={
            {t, stage, names} <-
              for(
                t <- @habit_rows,
                {stage, names} <- Enum.sort(t.names, :desc),
                names != [],
                do: {t, stage, names}
              )
          }
          id={"habit-names-#{t.team || "none"}-#{stage}"}
          class="mt-4 rounded-xl bg-muted/50 p-3 text-sm"
        >
          <p class="font-medium">
            {if @teams?, do: "#{t.team || "no team.name"}, "}{if @teams?,
              do: String.downcase(Stages.label(stage)),
              else: Stages.label(stage)}: {length(names)}
          </p>
          <p class="mt-1 text-xs text-muted-foreground">{names_note(stage)}</p>
          <p class="mt-2 flex flex-wrap gap-x-3 gap-y-1">
            <.link
              :for={name <- names}
              navigate={~p"/people/#{name}?#{DateRange.query(@range)}"}
              class="hover:text-accent-ink"
            >
              {name}
            </.link>
          </p>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          An active day has a human prompt in an interactive session or a permission prompt answered by hand. Agent work alone does not count. The stages count the active days of each person in the {Stages.window_days()} days to the end of the range: {Stages.cuts_text()}. Lapsed: active before, but not in these {Stages.window_days()} days. Not started: no active day in the stored data. When a holiday region is set, a public holiday without activity does not count as one of the {Stages.window_days()} days. Coverage: the people on the team roster in the regular or daily stage, divided by the roster. An admin sets the roster on the admin page. Only admins and leads see the names. Stage rules version {Stages.version()}.
        </p>
      </.card>

      <.card id="helpers" title="People who offer help">
        <ul :if={@helpers} class="divide-y divide-border text-sm">
          <li
            :for={{key, label} <- Practices.all()}
            id={"helpers-#{key}"}
            class="flex flex-wrap items-baseline gap-x-4 gap-y-1 py-2"
          >
            <span class="w-40 font-medium">{label}</span>
            <span class="flex min-w-0 flex-1 flex-wrap gap-x-3 gap-y-1">
              <.link
                :for={email <- Map.get(@helpers, key, [])}
                navigate={~p"/people/#{email}?#{DateRange.query(@range)}"}
                class="hover:text-accent-ink"
              >
                {email}
              </.link>
              <span :if={Map.get(@helpers, key, []) == []} class="text-muted-foreground">
                Nobody yet
              </span>
            </span>
          </li>
        </ul>
        <.empty :if={!@helpers}>
          This install has no user accounts, so people cannot offer help.
        </.empty>
        <p class="mt-3 text-xs text-muted-foreground">
          Each person adds a practice on their own person page. The list shows the people on the rosters of the teams in the filter, in name order.
        </p>
      </.card>

      <.card id="turn-classes" title={"Turn classes#{if @teams?, do: " by team"}"}>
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
          <GearedWeb.HealthLive.gap
            id="turn-classes-gap"
            signal={:prompt_features}
            gap={@prompt_gap.result}
          />
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          How people work with agents, as a description and not a score. Fixed rules (version {TurnClasses.version()}) give each human turn of an interactive session one class. The groups are steering (plan, correction, answer, instruct), relay (continue, retry, error paste), neutral (housekeeping, unclassified) and excluded (agent-started). Agent prompts are hand-backs of subagents and task notifications inside the turns. They are not in the shares. The client sends features of each prompt, never its text. A turn without the features, for example from an older client, is unclassified. No study validates these rules yet. A row with fewer than {TurnClasses.min_turns()} turns is low confidence. The page shows no person.
        </p>
      </.card>

      <.card id="supervision" title="Supervision load">
        <Supervision.table
          id="supervision-table"
          first={if @teams?, do: "Team and person", else: "Person"}
          rows={@load_rows}
        />
        <.empty :if={@load_rows == []} />
        <Supervision.note />
      </.card>

      <.card id="people" title="People">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Person</.th>
                <.th :if={@teams?}>Team</.th>
                <.th>Agents</.th>
                <.th numeric>Sessions</.th>
                <.th numeric>Active days</.th>
                <.th>Stage, 8 weeks</.th>
                <.th>Last active</.th>
              </tr>
            </thead>
            <tbody>
              <tr :for={person <- @p.people} class="border-t border-border">
                <td class="py-2.5 pr-4">
                  <.link
                    :if={person.person}
                    navigate={~p"/people/#{person.person}?#{DateRange.query(@range)}"}
                    class="hover:text-accent-ink"
                  >
                    {person.person}
                  </.link>
                  <span :if={!person.person}>unknown (no email in the data)</span>
                </td>
                <td :if={@teams?} class="py-2.5 pr-4">{person.team || "–"}</td>
                <td class="py-2.5 pr-4">{Enum.map_join(person.agents, ", ", &agent_label/1)}</td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {person.sessions}
                </td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {person.active_days}
                </td>
                <td class="py-2.5 pr-4 text-xs">
                  <span
                    :if={stage = person.person && @adoption.persons[String.downcase(person.person)]}
                    id={"stage-#{person.person}"}
                    class="flex items-center gap-2"
                  >
                    <PeopleViz.sparkline id={"spark-#{person.person}"} weeks={stage.weekly} />
                    {Stages.label(stage.stage)}{if(stage.days > 0,
                      do: ", #{stage.days} of #{Stages.window_days()} days"
                    )}
                  </span>
                </td>
                <td class="py-2.5 text-xs text-muted-foreground">
                  {ago(person.last_active)}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@p.people == []} />
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          A person is the email that the agent sends in OpenTelemetry, or the account ID without an email. The list is in name order. An active day has a human prompt in an interactive session or a permission prompt answered by hand. The stage uses the {Stages.window_days()} days to the end of the range. The bars show the active days of each of the last 8 weeks.
        </p>
      </.card>
    </Layouts.app>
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

  defp names_note("lapsed"),
    do:
      "Stopped using agents in the last #{Stages.window_days()} days. A change of work, a tool Geared does not see or friction can cause this."

  defp names_note("not_started"),
    do: "No active day in the data. Access, setup or a tool Geared does not see can cause this."

  defp short(nil), do: "unknown"
  defp short(person), do: person |> String.split("@") |> hd()

  attr :range, :map, required: true
  attr :team, :string, default: nil
  attr :access, :map, required: true
  attr :teams, :list, required: true
  attr :view, :string, required: true

  defp top(assigns) do
    ~H"""
    <.page_header eyebrow="People">
      Who uses the agents?
      <:subtitle>
        Delivered work, spend and human time for each person, adoption, seats and the supervision load. The fleet view has the agent fleet.
      </:subtitle>
    </.page_header>

    <div class="flex flex-wrap items-center gap-2">
      <.pill_group>
        <.pill
          :for={{key, label} <- [{"people", "People"}, {"team", "Agent fleet"}]}
          id={"view-#{key}"}
          active={key == @view}
          patch={~p"/adoption?#{params(@range, @team, key)}"}
        >
          {label}
        </.pill>
      </.pill_group>
      <Filters.teams
        :if={@teams != []}
        range={@range}
        chosen={@access.chosen_teams || []}
        teams={@teams}
      />
    </div>
    """
  end

  defp escape_bands, do: @escape_bands

  defp params(range, team, view) do
    range
    |> DateRange.query()
    |> Map.merge(%{team: team, view: if(view == "team", do: view)})
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end
end
