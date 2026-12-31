defmodule GearedWeb.PersonLive do
  @moduledoc """
  One person, as a coaching page. It follows the page anatomy of
  `docs/archive/vision.md`:

  1. The answer: the adoption stage of the person and its change from the
     previous window, then the delivered changes, the token cost and the human
     time.
  2. The coaching summary: the adoption stage with the active days of each
     week (`Geared.Analytics.Stages`) and the three totals of the person,
     Delivered, Token cost and Human time,
     with their change. The totals are the cells of
     `GearedWeb.Review.period/5` for the person, the same function as the
     cards of the home page.
  3. The "Show outcomes" switch (`outcomes=1`), as on the adoption page.
     When it is on, the changes per human hour and the token cost per merge
     show next to the median of everyone, and the practices next to the
     same median (`Geared.Analytics.Practices`).
  4. What to change: the top findings for the person, at most one of each
     kind, as on the home page (`Geared.Analytics.Trim.focus/1`), with a
     link to all of them. Each finding also shows on the page that its link
     opens.
  5. One line with the count of the changes for the person
     (`Geared.Annotations.for_person/2`) and a link to the newest one on
     the Changes page.
  6. Under the findings, where the person gets stuck
     (`Geared.Analytics.People.stuck/1`): tool failures, approvals by
     hand, interrupts and long waits. Next to them, the skills of the
     person, installed and run, with a "Not used" mark.
  7. Their sessions by repository over time (`Geared.Analytics.Timeline`),
     with the changes for the person as lines. Each repository links to
     its sessions.
  8. Rows: their recent sessions.

  "Copy as text" copies the page as Markdown (`markdown/1`), with the
  ratios only when the switch is on.

  The page has 2 charts, the active days and the sessions by repository,
  and 3 with the switch on. It
  ranks nobody: a median shows with its count of people, never with the
  values of other people.

  A member opens only their own page (`Geared.Accounts.analytics_filters/3`),
  and admins and leads open every page. The header says so in one line.
  The medians are over the team of the person when the org uses teams
  (`Geared.Accounts.teams?/0`), else over everyone.

  The person can offer help with a practice on their own page. Each view
  of the page by someone other than the person is logged once for each
  mount, and the person and the admins see the views of the last 30 days.
  An install without users has neither.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Accounts, Activity, Analytics, Annotations}
  alias Geared.Analytics.{People, Practices, SessionList, Skills, Stages, Timeline, Trim}

  alias GearedWeb.{
    Charts,
    Filters,
    Freshness,
    Leverage,
    Metrics,
    PageAnswer,
    PeopleSections,
    PeopleViz,
    Review,
    Table
  }

  @totals [:deliveries, :spend, :human_hours]
  @ratios [:leverage, :cost_per_change]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(%{"person" => person} = params, _uri, socket) do
    authorize(socket, params, :person, fn socket ->
      socket
      |> assign(outcomes: params["outcomes"] == "1", all_findings?: params["findings"] == "all")
      |> assign_person(person)
      |> log_view()
      |> load()
    end)
  end

  # One log row for each mount: a new range patches the page and does not
  # log again.
  defp log_view(%{assigns: %{logged: person, person: person}} = socket), do: socket

  defp log_view(socket) do
    :ok = Accounts.log_page_view(socket.assigns.current_scope, socket.assigns.person)
    assign(socket, logged: socket.assigns.person)
  end

  @impl true
  def handle_event("help", %{"practice" => practice}, socket) do
    scope = socket.assigns.current_scope

    if socket.assigns.own do
      Accounts.set_helper(scope, practice, practice not in socket.assigns.helping)
    end

    {:noreply, assign(socket, helping: Accounts.helper_practices(scope))}
  end

  defp assign_person(socket, person) do
    scope = socket.assigns.current_scope

    viewer =
      case scope do
        %{user: %{email: email}} -> email
        _ -> nil
      end

    own = viewer != nil and Accounts.same_person?(viewer, person)

    assign(socket,
      person: person,
      who: name(person, viewer),
      who_can_see: who_can_see(viewer, own, person),
      users: viewer != nil,
      own: own,
      helping: if(own, do: Accounts.helper_practices(scope), else: []),
      views:
        if(own or (viewer != nil and scope.role == "admin"),
          do: Accounts.page_views(person, DateTime.add(DateTime.utc_now(), -30 * 86_400))
        )
    )
  end

  defp median_of(nil), do: "the median of everyone"
  defp median_of(team), do: "the median of #{team}"

  # "you" for the viewer, else the name before the @.
  defp name(email, email), do: "you"
  defp name(email, _viewer), do: email |> String.split("@") |> hd()

  # Before the first account, Geared is open to everyone. After it, the
  # person (when they have an account), the admins and the leads.
  defp who_can_see(nil, _own, _person),
    do: "Everyone with access to this server can see this page."

  defp who_can_see(_viewer, true, _person), do: "You, the admins and the leads can see this page."

  defp who_can_see(_viewer, false, person) do
    if Accounts.get_user_by_email(person),
      do: "#{name(person, nil)}, the admins and the leads can see this page.",
      else: "Admins and leads can see this page."
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{range: range, person: person, who: who, outcomes: outcomes} = socket.assigns
    filters = DateRange.filters(range, socket.assigns.access)
    range_query = DateRange.query(range)
    period = Analytics.period(filters)

    team =
      if socket.assigns.teams?,
        do: period.overview.teams |> Enum.map(& &1.team) |> Enum.reject(&is_nil/1) |> List.first()

    data =
      Analytics.concurrently(%{
        extras: fn -> Review.extras(filters) end,
        synced: fn -> Freshness.pull_requests() end,
        findings: fn -> Analytics.findings(filters, period.overview, who) end,
        medians: fn -> if outcomes, do: People.medians(filters, team) end,
        practices: fn -> if outcomes, do: Practices.compare(filters, person, team) end,
        stage: fn -> stage_of(filters, person, team) end,
        # A person who stopped still shows the stage that they left.
        previous_stage: fn ->
          case Analytics.prior_window(filters) do
            nil -> nil
            window -> stage_of(window, person, team).stage
          end
        end,
        skills: fn -> Skills.list(filters) end,
        stuck: fn -> People.stuck(filters) end,
        sessions: fn -> SessionList.list(filters, limit: 10) end,
        timeline: fn -> Timeline.repos(filters) end,
        markers: fn ->
          Annotations.markers(team_filters(filters, team), Timeline.bucket(filters))
        end,
        changes: fn -> Annotations.for_person(socket.assigns.access, person) end
      })

    review = Review.period(filters, range_query, DateRange.label(range), period, data.extras)
    ratio = review.answers.ratio

    socket
    |> assign(Map.drop(data, [:extras]))
    |> assign(timeline: repo_links(data.timeline, range_query, filters, person))
    |> assign(
      team: team,
      cells: hd(review.columns).cells,
      compared: period.previous != nil,
      stage_change: stage_change(data.stage.stage, data.previous_stage, filters),
      answer:
        stage_answer(who, data.stage, data.previous_stage, range, filters) <>
          " " <> answer(who, period.overview.total, period.previous, range, filters),
      # Without changes per human hour, the ratios say why, as on the home
      # page.
      hint: if(ratio.value == "–", do: ratio.sentence),
      findings: Enum.map(data.findings, &Leverage.with_range(&1, range_query))
    )
    |> then(&assign(&1, markdown: markdown(&1.assigns)))
  end

  defp stage_of(filters, person, team),
    do: Analytics.adoption(filters, [{person, team}]).persons[String.downcase(person)]

  # "Ana is in the regular stage, with 12 active days in the last 28 days,
  # up from occasional 30 days earlier."
  defp stage_answer(who, %{stage: "not_started"}, _previous, _range, _filters),
    do:
      "#{String.capitalize(who)} #{if who == "you", do: "have", else: "has"} not started: no active day in the data."

  defp stage_answer(who, stage, previous, range, filters) do
    days =
      if stage.stage == "lapsed",
        do: "no active day",
        else: "#{stage.days} active #{if stage.days == 1, do: "day", else: "days"}"

    change = stage_change(stage.stage, previous, filters)

    "#{String.capitalize(who)} #{if who == "you", do: "are", else: "is"} in the #{String.downcase(Stages.label(stage.stage))} stage, with #{days} in the #{DateRange.trailing(range, Stages.window_text())}#{if change, do: ", " <> change}."
  end

  # The stage against the stage at the end of the previous window, in
  # words, or nil when the data does not cover that window.
  defp stage_change(_stage, nil, _filters), do: nil

  defp stage_change(stage, previous, filters) do
    earlier =
      case {filters[:step], round(DateTime.diff(filters.until, filters.since) / 86_400)} do
        {step, _days} when step in [:month, :month_to_date] -> "a month earlier"
        {_step, days} when days <= 1 -> "1 day earlier"
        {_step, days} -> "#{days} days earlier"
      end

    was = String.downcase(Stages.label(previous))

    cond do
      Stages.rank(stage) > Stages.rank(previous) -> "up from #{was} #{earlier}"
      Stages.rank(stage) < Stages.rank(previous) -> "down from #{was} #{earlier}"
      true -> "the same as #{earlier}"
    end
  end

  @doc """
  The person page as Markdown, for "Copy as text": the name, the window,
  the answer, the totals, the ratios next to the median when the switch is
  on, the skills and where the person gets stuck. Links are absolute.
  """
  def markdown(assigns) do
    %{person: person, cells: cells, medians: medians, team: team} = assigns
    base = Geared.Instance.base_url()

    totals =
      for m <- @totals ++ if(assigns.outcomes, do: @ratios, else: []) do
        cell = cells[m]

        median =
          if m in @ratios && medians[m].median,
            do: ", #{median_of(team)} #{Metrics.format(m, medians[m].median)}"

        change = if cell.change, do: ", #{Metrics.change_text(cell.change)}"
        "- #{Metrics.name(m)}: #{cell.value}#{change}#{median}"
      end

    Enum.join(
      [
        "# #{person}",
        DateRange.label(assigns.range),
        Enum.join(
          Enum.reject(
            [PageAnswer.no_data_since_text(assigns.range.stopped), assigns.answer],
            &is_nil/1
          ),
          " "
        ),
        "## Totals",
        Enum.join(totals, "\n"),
        "## Skills",
        skills_text(assigns.skills),
        "## " <> stuck_title(assigns.who),
        assigns.stuck |> stuck_lines() |> Enum.map_join("\n", &"- #{&1}"),
        "#{base}#{person_path(person, DateRange.query(assigns.range), assigns.outcomes)}"
      ],
      "\n\n"
    )
  end

  defp person_path(person, query, outcomes),
    do: ~p"/people/#{person}?#{PeopleSections.outcomes_query(query, outcomes)}"

  defp stuck_title("you"), do: "Where you get stuck"
  defp stuck_title(who), do: "Where #{who} gets stuck"

  defp skills_text(%{skills: []}), do: "No installed skill and no skill run."

  defp skills_text(%{skills: skills}) do
    Enum.map_join(skills, "\n", fn s -> "- #{s.name}: #{skill_state(s)}" end)
  end

  defp skill_state(%{installed: i, used: 0}) when i > 0, do: "Not used"
  defp skill_state(%{sessions: n}), do: "ran in #{sessions(n)}"

  defp sessions(1), do: "1 session"
  defp sessions(n), do: "#{n} sessions"

  @doc """
  The lines of the card "Where this person gets stuck", from
  `Geared.Analytics.People.stuck/1`.
  """
  def stuck_lines(stuck) do
    failures =
      if stuck.calls > 0,
        do:
          "Tool failures: #{stuck.failures} of #{stuck.calls} calls (#{Metrics.percent(stuck.failures / stuck.calls)})" <>
            if(stuck.tools != [],
              do: ". Most: " <> Enum.map_join(stuck.tools, ", ", &"#{&1.tool} #{&1.failures}"),
              else: ""
            ),
        else: "Tool failures: no tool call"

    turns =
      cond do
        stuck.turns == 0 ->
          ["Interrupts and long waits: no turn with a human prompt"]

        stuck.ended == 0 ->
          ["Interrupts: not collected, the turns have no end from the hook", long_waits(stuck)]

        true ->
          ["Interrupts: #{stuck.interrupted} of #{stuck.ended} turns", long_waits(stuck)]
      end

    [failures, "Approvals by hand: #{stuck.approvals}" | turns]
  end

  defp long_waits(stuck) do
    "Long waits: #{stuck.long_waits} of #{stuck.turns} turns waited more than #{div(Geared.Analytics.Timing.away(), 60)} minutes for an answer"
  end

  # "You delivered 12 changes with agents in the last 30 days, 20% more
  # than the 30 days before. Token cost was $340.00 based on agent estimates or API list prices, and human
  # time was 9.5 h."
  defp answer(who, total, previous, range, filters) do
    change =
      PageAnswer.change_part(
        :deliveries,
        total.deliveries,
        previous && previous.deliveries,
        filters
      )

    "#{String.capitalize(who)} delivered #{changes(total.deliveries)} with agents #{PageAnswer.window_words(range)}#{change}. " <>
      "#{Metrics.name(:spend)} was #{Metrics.format(:spend, total.spend)} #{Metrics.short(:spend)}, and #{String.downcase(Metrics.name(:human_hours))} was #{Metrics.format(:human_hours, total.human_hours)}."
  end

  defp changes(1), do: "1 change"
  defp changes(n), do: "#{n} changes"

  defp changes_for(1, who), do: "1 change for #{who}"
  defp changes_for(n, who), do: "#{n} changes for #{who}"

  defp people(1), do: "1 person"
  defp people(n), do: "#{n} people"

  defp stage_text(%{stage: stage, days: days}) when stage in ~w(tried occasional regular daily),
    do:
      "#{days} active #{if days == 1, do: "day", else: "days"} in the #{Stages.window_text()} to the end of the range."

  defp stage_text(%{stage: "lapsed"}),
    do:
      "Stopped using agents in the last #{Stages.window_text()}. A change of work, a tool Geared does not see or friction can cause this."

  defp stage_text(%{stage: "not_started"}), do: "No active day in the data."

  defp missing("plan"), do: "no turn has a permission mode."
  defp missing("subagents"), do: "the sessions send no model requests."
  defp missing(key) when key in ~w(skill mcp), do: "the sessions send no tool calls."
  defp missing("parallel"), do: "the sessions have no human turns."

  # Each repository row links to the sessions of the person in it, with
  # the filters of the page.
  defp repo_links(timeline, range_query, filters, person) do
    rows =
      for row <- timeline.rows do
        href = Filters.path(range_query, filters, "/sessions", person: person, repo: row.key)
        Map.put(row, :href, row.key && href)
      end

    %{timeline | rows: rows}
  end

  # Without a team filter, the changes of the team of the person mark the
  # chart, not those of the other teams.
  defp team_filters(%{teams: :all} = filters, team) when is_binary(team),
    do: %{filters | teams: [team]}

  defp team_filters(filters, _team), do: filters

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    assigns = assign(assigns, totals: @totals, ratios: @ratios)

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        {@person |> String.split("@") |> hd()}
        <:line :if={@team}>Team {@team}</:line>
        <:subtitle>
          <span class="text-xs">{@person}</span>
          <span id="who-can-see" class="mt-1 flex items-center gap-1.5 text-xs">
            <.icon name="hero-eye-micro" class="size-3.5 shrink-0" />
            {@who_can_see}
          </span>
        </:subtitle>
        <:actions>
          <Table.copy id="person-copy" text="person-markdown" />
          <.button navigate={Filters.nav_path(~p"/adoption", @range.query)} variant="ghost">
            <.icon name="hero-arrow-left-micro" class="size-4" /> Adoption
          </.button>
        </:actions>
      </.page_header>

      <pre id="person-markdown" class="hidden">{@markdown}</pre>

      <PageAnswer.answer range={@range} compared={@compared} synced={@synced}>
        {@answer}
      </PageAnswer.answer>

      <GearedWeb.ChartLinks.explore
        section={:person}
        range={@range}
        access={@access}
        outcomes={@outcomes}
      />

      <section id="coaching" class="space-y-3">
        <div class="grid items-stretch gap-3 sm:grid-cols-2 lg:grid-cols-4">
          <.card
            id="stage"
            title={"Adoption stage: #{DateRange.trailing(@range, Stages.window_text())}"}
          >
            <GearedWeb.Charts.axes x="Week, oldest first" y="Active days (0–7)" />
            <div class="flex items-center gap-3">
              <span id="stage-label" class="text-2xl font-bold tracking-tight">
                {Stages.label(@stage.stage)}
              </span>
              <PeopleViz.sparkline id="stage-spark" weeks={@stage.weekly} />
            </div>
            <p :if={@stage_change} id="stage-change" class="mt-2 text-sm font-medium">
              {String.capitalize(@stage_change)}
            </p>
            <p class="mt-3 text-sm">{stage_text(@stage)}</p>
            <p class="mt-2 text-xs text-muted-foreground">
              The bars show the active days of each of the last 8 weeks. An active day has a human prompt in an interactive session or a permission prompt answered by hand.
            </p>
          </.card>

          <.total
            :for={m <- @totals}
            id={"total-#{m}"}
            metric={m}
            cell={@cells[m]}
          />
        </div>
        <PeopleSections.outcomes_switch
          on={@outcomes}
          patch={person_path(@person, @range.query, !@outcomes)}
        />

        <div :if={@outcomes} class="grid items-start gap-3 lg:grid-cols-3">
          <.card id="ratios" title={"Ratios next to #{median_of(@team)}"}>
            <p :if={@hint} id="ratios-hint" class="mb-3 text-sm text-muted-foreground">{@hint}</p>
            <div class="divide-y divide-border">
              <div :for={m <- @ratios} id={"ratio-#{m}"} class="py-3 first:pt-0 last:pb-0">
                <p id={"ratio-#{m}-metric"} class="text-sm font-medium" title={Metrics.label(m)}>
                  {Metrics.name(m)}
                </p>
                <div class="mt-1 flex flex-wrap items-baseline gap-x-2 gap-y-1">
                  <span id={"ratio-#{m}-value"} class="text-2xl font-semibold tabular-nums">
                    {@cells[m].value}
                  </span>
                  <.change :if={@cells[m].change} id={"ratio-#{m}-change"} change={@cells[m].change} />
                  <.low_confidence
                    :if={@cells[m].low_confidence}
                    id={"ratio-#{m}-low-confidence"}
                    n={elem(@cells[m].low_confidence, 0)}
                    unit={elem(@cells[m].low_confidence, 1)}
                  />
                </div>
                <p :if={@cells[m].detail} class="text-xs tabular-nums text-muted-foreground">
                  {@cells[m].detail}
                </p>
                <%!-- A value that Geared cannot know has nothing to compare. --%>
                <p :if={@cells[m].value != "–"} id={"ratio-#{m}-median"} class="mt-1.5 text-sm">
                  {String.capitalize(median_of(@team))}:
                  <%= if @medians[m].median do %>
                    <span class="font-semibold tabular-nums">
                      {Metrics.format(m, @medians[m].median)}
                    </span>
                    <span class="text-muted-foreground">from {people(@medians[m].people)}</span>
                  <% else %>
                    <span class="text-muted-foreground">nobody has a value in this period</span>
                  <% end %>
                </p>
              </div>
            </div>
            <p class="mt-3 text-xs text-muted-foreground">
              {Metrics.label(:leverage)}. {Metrics.label(:cost_per_change)}. The median is over the people{if(
                @team,
                do: " in #{@team}"
              )} with a value. The page shows no value and no rank of another person.
            </p>
          </.card>

          <.card id="practices" title={"Practices next to #{median_of(@team)}"} class="lg:col-span-2">
            <GearedWeb.Charts.axes x="Share of sessions (0–100%)" y="Practice" />
            <ul class="divide-y divide-border">
              <li
                :for={row <- @practices.rows}
                id={"practice-#{row.key}"}
                class="flex flex-wrap items-center gap-x-4 gap-y-1 py-2.5"
              >
                <span class="w-36 text-sm font-medium">{row.label}</span>
                <PeopleViz.share_dots
                  id={"practice-#{row.key}-dots"}
                  share={row.share}
                  median={row.median}
                />
                <span class="min-w-0 flex-1 text-xs text-muted-foreground">
                  <%= if row.share do %>
                    {String.capitalize(@who)}: {Metrics.percent(row.share)} of {row.known} sessions.
                    <.low_confidence
                      :if={row.known < elem(People.min_sample(), 0)}
                      n={row.known}
                      unit="sessions"
                    />
                  <% else %>
                    Not collected for {@who}: {missing(row.key)}
                  <% end %>
                  {String.capitalize(median_of(@team))}: {if(row.median,
                    do: "#{Metrics.percent(row.median)} (#{row.people} people)",
                    else: "no data"
                  )}.
                </span>
                <button
                  :if={@own}
                  id={"help-#{row.key}"}
                  type="button"
                  phx-click="help"
                  phx-value-practice={row.key}
                  class={[
                    "rounded-full border px-2.5 py-1 text-xs transition-colors",
                    if(row.key in @helping,
                      do: "border-accent-ink bg-accent-ink/10 text-accent-ink",
                      else: "border-border text-muted-foreground hover:text-foreground"
                    )
                  ]}
                >
                  {if(row.key in @helping, do: "You offer help", else: "Offer help")}
                </button>
              </li>
            </ul>
            <p class="mt-3 text-xs text-muted-foreground">
              The share of the interactive sessions{if(@team, do: " in #{@team}")} with each practice, of the sessions that send the signal. The dot is {@who}, the line is {median_of(
                @team
              )}, over the people with a share. Plan mode needs the Geared hook. A parallel session overlaps with another session in human time.
              <span :if={@own}>
                Select "Offer help" to show your name in the list of people who offer help with a practice.
              </span>
              <span :if={!@users}>
                This install has no user accounts, so people cannot offer help and Geared keeps no access log.
              </span>
            </p>
          </.card>
        </div>
      </section>

      <div class="grid items-start gap-3 lg:grid-cols-2">
        <Leverage.trim
          here={@range.path}
          findings={if(@all_findings?, do: @findings, else: Trim.focus(@findings))}
          title="What to change"
          synced={@synced}
        >
          <.link
            :if={length(@findings) > length(Trim.focus(@findings))}
            id="all-findings"
            patch={Table.with_query(@range, findings: if(!@all_findings?, do: "all"))}
            class="mt-2 inline-block text-sm font-medium text-accent-ink hover:underline"
          >
            {if @all_findings?,
              do: "Show the top #{length(Trim.focus(@findings))}",
              else: "See all #{length(@findings)} findings"}
          </.link>
          <div id="stuck" class="mt-4 border-t border-border pt-4">
            <h3 class="text-sm font-medium">{stuck_title(@who)}</h3>
            <ul class="divide-y divide-border text-sm">
              <li
                :for={{line, i} <- Enum.with_index(stuck_lines(@stuck))}
                id={"stuck-#{i}"}
                class="py-2"
              >
                {line}
              </li>
            </ul>
            <p :if={@stuck.tools != []} class="mt-2 flex flex-wrap gap-x-3 gap-y-1 text-xs">
              <.link
                :for={t <- @stuck.tools}
                id={"stuck-tool-#{t.tool}"}
                navigate={
                  ~p"/tool-failures?#{Map.merge(DateRange.query(@range), %{person: @person, tool: t.tool})}"
                }
                class="text-accent-ink hover:underline"
              >
                {t.tool} failures
              </.link>
            </p>
            <p class="mt-3 text-xs text-muted-foreground">
              An interrupt stops the agent during a turn, and only the hook sends it. A long wait is a turn that waited more than {div(
                Geared.Analytics.Timing.away(),
                60
              )} minutes for the next prompt.
            </p>
          </div>
        </Leverage.trim>
        <.card id="skills" title="Skills">
          <ul :if={@skills.skills != []} class="divide-y divide-border text-sm">
            <li
              :for={s <- @skills.skills}
              id={"skill-#{s.name}"}
              class="flex items-baseline justify-between gap-4 py-2"
            >
              <span class="truncate font-mono text-xs">{s.name}</span>
              <span class="shrink-0 text-xs tabular-nums">
                <span
                  :if={s.installed > 0 and s.used == 0}
                  id={"skill-#{s.name}-unused"}
                  class="rounded bg-warning/15 px-1.5 py-0.5 text-warning"
                >
                  Not used
                </span>
                <.link
                  :if={s.sessions > 0}
                  navigate={
                    ~p"/sessions?#{Map.merge(DateRange.query(@range), %{person: @person, skill: s.name})}"
                  }
                  class="text-muted-foreground hover:text-accent-ink"
                >
                  Ran in {sessions(s.sessions)}
                </.link>
              </span>
            </li>
          </ul>
          <.empty :if={@skills.skills == []} range={@range}>
            No installed skill and no skill run in this period.
          </.empty>
          <p class="mt-3 text-xs text-muted-foreground">
            <%= if @skills.reporting > 0 do %>
              Installed: the skills in the list that the Geared client sends at each session start. Not used: installed, but no run in this period.
            <% else %>
              The Geared client of {@who} sends no list of installed skills, so the card shows only the skills that ran.
            <% end %>
          </p>
        </.card>
      </div>

      <p :if={@changes != []} id="person-changes" class="text-sm">
        {changes_for(length(@changes), @who)}. The newest:
        <.link
          id="person-change-newest"
          navigate={~p"/changes?#{%{id: hd(@changes).id}}"}
          class="font-medium text-accent-ink hover:underline"
        >
          {hd(@changes).title}
        </.link>
        <span class="text-xs text-muted-foreground">
          ({Calendar.strftime(hd(@changes).local_at, "%b %-d, %Y")})
        </span>
      </p>

      <.card id="repos-timeline" title="Sessions by repository">
        <Charts.timeline
          :if={@timeline.rows != []}
          id="repos-chart"
          x_axis={String.capitalize(@timeline.bucket)}
          y_axis="Sessions above, repositories below"
          buckets={@timeline.buckets}
          rows={@timeline.rows}
          noun="sessions"
          markers={@markers}
          bucket_label={&Charts.bucket_label(&1, @timeline.bucket)}
        />
        <p :if={@timeline.rows == []} class="text-sm text-muted-foreground">
          No sessions in this period.
        </p>
        <p
          :if={@timeline.rows != []}
          id="repos-timeline-how"
          class="mt-2 text-xs text-muted-foreground"
        >
          A dot is the sessions of one {@timeline.bucket} in one repository. A larger dot is more sessions. A session in two repositories counts in both rows. The columns on top add up the rows.
          <span :if={@markers != []}>The lines are changes from the Changes page.</span>
        </p>
      </.card>

      <.card id="recent" title="Recent sessions">
        <GearedWeb.SessionsLive.sessions_table
          id="recent-table"
          rows={@sessions.rows}
          range={@range}
          teams?={@teams?}
        />
        <p class="mt-3 flex flex-wrap gap-2">
          <.button
            id="all-sessions"
            navigate={~p"/sessions?#{Map.put(DateRange.query(@range), :person, @person)}"}
          >
            All {@sessions.total} sessions <.icon name="hero-arrow-right-micro" class="size-4" />
          </.button>
          <.button
            :if={@own}
            id="own-labels"
            navigate={~p"/labels?#{DateRange.query(@range)}"}
            variant="outline"
          >
            Label your turns <.icon name="hero-arrow-right-micro" class="size-4" />
          </.button>
        </p>
      </.card>

      <p>
        <.button
          navigate={~p"/context?#{Map.put(DateRange.query(@range), :person, @person)}"}
          variant="outline"
        >
          Context and cost for {@person |> String.split("@") |> hd()}
          <.icon name="hero-arrow-right-micro" class="size-4" />
        </.button>
      </p>

      <.card :if={@views} id="viewed-by" title="Viewed by: last 30 days">
        <ul :if={@views != []} class="divide-y divide-border text-sm">
          <li :for={{v, i} <- Enum.with_index(@views)} id={"view-#{i}"} class="flex gap-3 py-2">
            <span class="flex-1">{v.viewer}</span>
            <span class="text-xs tabular-nums text-muted-foreground">
              {Calendar.strftime(v.viewed_at, "%b %-d, %H:%M")} UTC
            </span>
          </li>
        </ul>
        <.empty :if={@views == []}>Nobody else opened this page in the last 30 days.</.empty>
        <p class="mt-3 text-xs text-muted-foreground">
          Geared logs each view of this page by a person other than {@who}. Only {@who} and the admins see this list.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :metric, :atom, required: true, doc: "the total, a metric of `GearedWeb.Metrics`"
  attr :cell, :map, required: true, doc: "a cell of `GearedWeb.Review.period/5`"

  # One of the three totals of the person: the value, its change and the
  # metric with its base.
  defp total(assigns) do
    ~H"""
    <div id={@id} class="flex min-w-0 flex-col rounded-2xl border border-border bg-card p-5">
      <div class="text-sm font-semibold text-accent-ink">
        {Metrics.name(@metric)}
      </div>
      <div class="mt-3 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span id={"#{@id}-value"} class="text-4xl font-bold leading-none tracking-tight">
          {Review.big(@metric, @cell)}
        </span>
        <.change :if={@cell.change} id={"#{@id}-change"} change={@cell.change} />
      </div>
      <p id={"#{@id}-metric"} class="mt-auto pt-3 text-xs text-muted-foreground">
        {Metrics.label(@metric)}
      </p>
    </div>
    """
  end
end
