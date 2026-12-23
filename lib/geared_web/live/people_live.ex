defmodule GearedWeb.PeopleLive do
  @moduledoc """
  The adoption page at `/adoption`: who uses the agents, and how? It
  follows the page anatomy of `docs/vision.md`:

  1. The question, as the title.
  2. The answer: the active people with their change, and the people in
     the regular or daily stage (`GearedWeb.Answers.adoption/5`). One
     freshness line.
  3. Breakdown: the active people per week and the adoption stages. With
     teams, the sessions of each team over time (`Geared.Analytics.Timeline`),
     with the people and the sessions per person of each team at the end of
     its row, and the changes of the Changes page as lines, so a rollout
     shows next to the use after it.
  4. Rows: each person with their adoption first (the stage, the active
     days, the weekly bars and the practices), then the totals with small
     bars, with pages and a CSV export. The outcome ratios show only with
     the "Show outcomes" switch (`outcomes=1`).
  5. The people who offer help.

  Only a lead or an admin opens the page: a member goes to their own
  person page. The table sorts by name until the viewer picks a column, so
  the page does not open on a rank.

  The page is also the list of people behind each count of people: with
  `stage` (and `stage_team` when teams are on), `installed` or `ran` (a
  skill), the table shows exactly the people of that count
  (`people_filter/3`).
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Accounts, Activity, Analytics, Annotations}
  alias Geared.Analytics.{Outcomes, People, Practices, Skills, Stages, Timeline}

  alias GearedWeb.{
    Answers,
    Charts,
    DeliveryViz,
    Filters,
    PageAnswer,
    PeopleSections,
    PeopleViz,
    Table
  }

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @doc """
  The columns of the CSV export of the people table, with the sort keys of
  `GearedWeb.PeopleSections.sort/3`. The headers add the unit of each value.
  """
  def columns do
    [
      %{key: "person", label: "Person", numeric: false, csv: & &1.person},
      %{key: nil, label: "Team", numeric: false, csv: & &1.team},
      %{key: "stage", label: "Stage", numeric: true, csv: &(&1.stage && Stages.label(&1.stage))},
      %{key: "days", label: "Active days", numeric: true, csv: & &1.days},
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
    p = Analytics.people(filters)
    teams = Map.new(p.people, &{&1.person, &1.team})
    adoption = Analytics.adoption(filters, for(r <- p.people, r.person, do: {r.person, r.team}))
    t = table(params)

    rows =
      filters
      |> People.numbers()
      |> only(people_filter(params, filters, adoption))
      |> PeopleSections.with_adoption(adoption.persons, Practices.by_person(filters))
      |> PeopleSections.sort(t.sort, t.dir)
      |> Enum.map(&Map.put(&1, :team, teams[&1.person]))

    {:ok, "people", columns(), rows}
  end

  def export(_range, _access, _params), do: :error

  # Without the switch, an outcome ratio is no sort key, so the table
  # never sorts by a hidden column.
  defp table(params) do
    hidden = if outcomes?(params), do: [], else: PeopleSections.outcome_keys()
    params = if params["sort"] in hidden, do: Map.drop(params, ~w(sort dir)), else: params
    Table.params(params, columns(), {"person", "asc"})
  end

  defp outcomes?(params), do: params["outcomes"] == "1"

  @doc """
  The people of one count of people of the URL `params`, as
  `%{label, names}`, or nil without a people filter. The names come from
  the same data as the count, so the list has exactly that many people:

  - `stage`: the people in the stage (`Geared.Analytics.People.adoption/2`),
    and with `stage_team` only the people that count for that team (`none`
    for the sessions without a team).
  - `installed` and `ran`: the people who installed or ran the skill
    (`Geared.Analytics.Skills.people/2`).
  """
  def people_filter(%{"stage" => stage} = params, filters, adoption) do
    if stage in Stages.stages() do
      team = params["stage_team"]
      names = for {_key, p} <- adoption.persons, p.stage == stage, in_team?(p, team), do: p.person
      %{label: stage_label(stage, team), names: Enum.sort(names)}
    else
      people_filter(Map.delete(params, "stage"), filters, adoption)
    end
  end

  def people_filter(%{"installed" => skill}, filters, _adoption) when skill != "",
    do: %{label: "Installed #{skill}", names: Skills.people(filters, skill).installed}

  def people_filter(%{"ran" => skill}, filters, _adoption) when skill != "",
    do: %{label: "Ran #{skill}", names: Skills.people(filters, skill).ran}

  def people_filter(_params, _filters, _adoption), do: nil

  defp in_team?(_person, team) when team in [nil, ""], do: true
  defp in_team?(person, "none"), do: nil in person.teams
  defp in_team?(person, team), do: team in person.teams

  defp stage_label(stage, team) when team in [nil, ""], do: Stages.label(stage)
  defp stage_label(stage, "none"), do: "No team, #{String.downcase(Stages.label(stage))}"
  defp stage_label(stage, team), do: "#{team}, #{String.downcase(Stages.label(stage))}"

  # The rows of the people of a filter, one for each name: their row of
  # `People.numbers/1`, or a blank row without a session in the window.
  defp only(rows, nil), do: rows

  defp only(rows, %{names: names}) do
    by_key = for r <- rows, r.person, into: %{}, do: {String.downcase(r.person), r}
    for name <- names, do: Map.get(by_key, String.downcase(name)) || People.blank_row(name)
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :person, fn socket ->
      case socket.assigns.access.person do
        nil ->
          socket
          |> assign(table: table(params), params: params, outcomes: outcomes?(params))
          |> assign(synced: GearedWeb.Freshness.pull_requests())
          |> load()

        # A member sees only their own numbers, on their person page.
        person ->
          push_navigate(socket, to: ~p"/people/#{person}")
      end
    end)
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{range: range, teams?: teams?} = socket.assigns
    filters = DateRange.filters(range, socket.assigns.access)

    # The per-person numbers and the previous window run next to the other
    # sections, so the page waits for the slowest part, not for the sum.
    numbers = Task.async(fn -> People.numbers(filters) end)
    previous = Task.async(fn -> PageAnswer.previous(filters, &Analytics.people(&1).active) end)
    practices = Task.async(fn -> Practices.by_person(filters) end)
    timeline = Task.async(fn -> if teams?, do: Timeline.teams(filters) end)
    merged = Task.async(fn -> merged_lanes(filters) end)
    week = Task.async(fn -> week_grid(filters) end)
    p = Analytics.people(filters)
    adoption = Analytics.adoption(filters, for(r <- p.people, r.person, do: {r.person, r.team}))
    filter = people_filter(socket.assigns.params, filters, adoption)

    all_numbers = Task.await(numbers, :infinity)

    numbers =
      all_numbers
      |> only(filter)
      |> PeopleSections.with_adoption(adoption.persons, Task.await(practices, :infinity))

    previous = Task.await(previous, :infinity)
    %{sort: sort, dir: dir} = socket.assigns.table

    {number_rows, table} =
      numbers |> PeopleSections.sort(sort, dir) |> Table.slice(socket.assigns.table)

    stages = adoption.everyone.stages

    assign(socket,
      answer:
        Answers.adoption(
          p.active,
          previous,
          (stages["regular"] || 0) + (stages["daily"] || 0),
          p.agent_only,
          range,
          filters
        ),
      compared: previous != nil,
      filter: filter,
      number_rows: number_rows,
      table: table,
      p: p,
      adoption: adoption,
      # Without teams, the by team tables have one row for everyone.
      habit_rows: if(teams?, do: adoption.teams, else: [adoption.everyone]),
      helpers: if(Accounts.users?(), do: Accounts.helpers(filters.teams)),
      timeline: timeline |> Task.await(:infinity) |> team_rows(filters, DateRange.query(range)),
      weeks: Enum.map(p.weekly, &elem(&1, 0)),
      weekly: Map.new(p.weekly, fn {w, n} -> {{w, "people"}, n} end),
      person_teams: if(teams?, do: Map.new(p.people, &{&1.person, &1.team})),
      merged:
        merged
        |> Task.await(:infinity)
        |> laid(all_numbers, if(teams?, do: Map.new(p.people, &{&1.person, &1.team}))),
      team_colors: team_colors(socket.assigns.known_teams),
      week: Task.await(week, :infinity),
      max: %{
        "deliveries" => numbers |> Enum.map(& &1.deliveries) |> Enum.max(fn -> 0 end),
        "hours" => numbers |> Enum.map(& &1.human_hours) |> Enum.max(fn -> 0 end)
      },
      numbers: numbers
    )
  end

  # The merged changes of the window, with the spend and the merges of
  # each bucket of the frame (`GearedWeb.DeliveryViz.frame/2`).
  defp merged_lanes(filters) do
    changes = Outcomes.merged(filters)
    frame = DeliveryViz.frame(filters, changes)
    series = Analytics.series(filters, frame.bucket)
    buckets = Enum.map(series.buckets, &NaiveDateTime.truncate(&1, :second))

    spend =
      Enum.reduce(series.rows, %{}, fn r, acc ->
        Map.update(
          acc,
          NaiveDateTime.truncate(r.bucket, :second),
          r.cost || 0,
          &(&1 + (r.cost || 0))
        )
      end)

    merges = Enum.frequencies_by(changes, &DeliveryViz.bucket_of(&1.local, frame.bucket))
    Map.merge(frame, %{changes: changes, buckets: buckets, spend: spend, merges: merges})
  end

  # The typical week of the active hours of the people in the window.
  defp week_grid(filters) do
    [since, until] = Analytics.local_times([filters.since, filters.until])

    filters
    |> People.active_hours(Analytics.timezone())
    |> PeopleViz.week_grid(since, until)
  end

  defp laid(merged, numbers, team_of) do
    laid = DeliveryViz.lanes(numbers, merged.changes, team_of)

    text =
      DeliveryViz.lanes_text(
        laid,
        merged.changes,
        merged.buckets,
        merged.spend,
        merged.merges,
        merged.bucket
      )

    Map.merge(merged, %{laid: laid, text: text})
  end

  # The four chart colors follow the order of the known teams, so a team
  # keeps its color under any filter. Later teams are gray.
  defp team_colors(teams) do
    teams
    |> Enum.with_index(1)
    |> Map.new(fn {team, i} ->
      {team, if(i <= 4, do: "var(--chart-#{i})", else: "var(--muted-foreground)")}
    end)
  end

  defp lane_href(%{key: nil}, _kind, _range), do: nil
  defp lane_href(lane, :teams, range), do: Table.with_query(range, team: lane.key, page: nil)
  defp lane_href(lane, :people, range), do: ~p"/people/#{lane.key}?#{DateRange.query(range)}"

  # Each team row links to its sessions with the filters of the page and
  # ends with the people of its sessions and their sessions per person. The
  # changes mark the same buckets.
  defp team_rows(nil, _filters, _range_query), do: nil

  defp team_rows(timeline, filters, range_query) do
    rows =
      for row <- timeline.rows do
        Map.merge(row, %{
          href: row.key && Filters.path(range_query, filters, "/sessions", team: row.key),
          note:
            row.people > 0 &&
              "#{people(row.people)} · #{Float.round(row.sessions / row.people, 1)} per person"
        })
      end

    Map.merge(timeline, %{rows: rows, markers: Annotations.markers(filters, timeline.bucket)})
  end

  defp people(1), do: "1 person"
  defp people(n), do: "#{n} people"

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Adoption
        <:line>Who uses the agents, and how?</:line>
      </.page_header>

      <Filters.teams
        :if={@known_teams != []}
        range={@range}
        chosen={@access.chosen_teams || []}
        teams={@known_teams}
      />

      <PageAnswer.answer range={@range} compared={@compared} synced={@synced}>
        {@answer}
      </PageAnswer.answer>

      <.link
        :if={!@outcomes}
        id="show-chart-outcomes"
        patch={path(PeopleSections.outcomes_query(@range.query, true))}
        class="inline-flex text-sm font-medium text-accent-ink hover:underline"
      >Show outcomes and comparison charts</.link>
      <GearedWeb.ChartLinks.explore
        :if={@outcomes}
        section={:adoption}
        range={@range}
        access={@access}
      />

      <.card
        id="merged-lanes"
        title={"Merged changes by #{if @merged.laid.kind == :teams, do: "team", else: "person"}"}
      >
        <.empty :if={@merged.changes == []} range={@range}>
          No agent change merged in this range.
        </.empty>
        <div :if={@merged.changes != []}>
          <p id="merged-lanes-headline" class="mb-1 max-w-4xl text-base font-medium text-balance">
            {@merged.text.headline}
          </p>
          <p class="mb-2 text-xs text-muted-foreground">
            Each dot is one agent pull request, at the time it merged. The lines are spend and merged changes, each as a share of its own busiest {@merged.bucket}.
          </p>
          <DeliveryViz.lanes
            id="chart-merged-lanes"
            laid={@merged.laid}
            since={@merged.since}
            until={@merged.until}
            bucket={@merged.bucket}
            buckets={@merged.buckets}
            spend={@merged.spend}
            merges={@merged.merges}
            markers={@merged.markers}
            colors={@team_colors}
            href={&lane_href(&1, @merged.laid.kind, @range)}
          />
          <p id="merged-lanes-takeaway" class="mt-2 text-sm">
            {@merged.text.takeaway}
            <span :if={@merged.laid.more > 0}>
              {@merged.laid.more} more people are in the Each person table.
            </span>
          </p>
          <p class="mt-1 text-xs text-muted-foreground">
            Spend per merged change is all the spend of a person divided by the changes they merged.
            <span :if={@merged.laid.kind == :teams}>A click on a team shows its people.</span>
            <span :if={@merged.markers != []}>The dashed lines are changes from the Changes page.</span>
          </p>
        </div>
      </.card>

      <.card id="busy-week" title="Busiest times of the week">
        <.empty :if={!@week.peak} range={@range}>Nobody was active in this range.</.empty>
        <div :if={@week.peak}>
          <p id="busy-week-headline" class="mb-1 max-w-4xl text-base font-medium text-balance">
            {PeopleViz.week_text(@week)}
          </p>
          <p class="mb-2 text-xs text-muted-foreground">
            Each cell is the number of people with a human prompt or an approval by hand in that hour, on an average day of that weekday in this range. The times are in {Analytics.timezone()}.
          </p>
          <PeopleViz.week_grid id="chart-busy-week" grid={@week} />
        </div>
      </.card>

      <div class="grid items-start gap-3 lg:grid-cols-[minmax(0,1fr)_minmax(34rem,1.3fr)]">
        <.card id="weekly" title="Active people per week">
          <.empty :if={Enum.all?(Map.values(@weekly), &(&1 == 0))} range={@range}>
            Nobody was active in this range.
          </.empty>
          <Charts.stacked_columns
            :if={Enum.any?(Map.values(@weekly), &(&1 > 0))}
            id="chart-weekly"
            x_axis="Week"
            y_axis="Active people"
            buckets={@weeks}
            series={[{"people", "People", "var(--chart-2)"}]}
            values={@weekly}
            format={&int/1}
            integer
            bucket_label={&Calendar.strftime(&1, "%b %-d")}
          />
          <p class="mt-2 text-xs text-muted-foreground">
            People with at least one active day in each week: a human prompt or an approval by hand.
          </p>
        </.card>

        <.card
          id="habit"
          title={"Adoption stages#{if @teams?, do: " by team"}: #{DateRange.trailing(@range, Stages.window_text())}"}
        >
          <div class="overflow-x-auto">
            <table
              id="habit-table"
              phx-hook="MobileTable"
              class="w-full text-sm [&_th]:pr-2 [&_td]:pr-2"
            >
              <thead>
                <tr>
                  <.th>{if @teams?, do: "Team", else: "Group"}</.th>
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
                  <td class="py-2.5 pr-4 text-sm">
                    {if @teams?, do: team_label(t.team), else: "Selection"}
                  </td>
                  <td :for={stage <- Stages.stages()} class="py-2.5 pr-4 text-right tabular-nums">
                    <.link
                      :if={t.stages[stage] > 0}
                      id={"habit-#{t.team || "none"}-#{stage}"}
                      patch={stage_path(@range, @teams?, t.team, stage)}
                      class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                    >
                      {t.stages[stage]}
                    </.link>
                    <span :if={t.stages[stage] == 0}>0</span>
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
            <.empty :if={@habit_rows == []} range={@range} />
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
              {if @teams?, do: "#{team_label(t.team)}, "}{if @teams?,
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
          <p id="habit-line" class="mt-3 text-xs text-muted-foreground">
            A stage counts the days on which each person worked with an agent.
          </p>
          <.how id="habit-how" summary="How are stages counted?">
            <p>
              An active day has a human prompt in an interactive session or a permission prompt answered by hand. Agent work alone does not count. The stages count the active days of each person in the {Stages.window_text()} to the end of the range: {Stages.cuts_text()}.
            </p>
            <p>
              Lapsed: active before, but not in these {Stages.window_text()}. Not started: no active day in the stored data. When a holiday region is set, a public holiday without activity does not count as one of the {Stages.window_days()} days.
            </p>
            <p>
              Coverage: the people on the team roster in the regular or daily stage, divided by the roster. An admin sets the roster on the admin page. Only admins and leads see the names. Stage rules version {Stages.version()}.
            </p>
          </.how>
        </.card>
      </div>

      <.card :if={@timeline} id="teams-timeline" title="Sessions by team">
        <Charts.timeline
          :if={@timeline.rows != []}
          id="teams-chart"
          x_axis={String.capitalize(@timeline.bucket)}
          y_axis="Sessions above, teams below"
          buckets={@timeline.buckets}
          rows={@timeline.rows}
          noun="sessions"
          markers={@timeline.markers}
          bucket_label={&Charts.bucket_label(&1, @timeline.bucket)}
        />
        <.empty :if={@timeline.rows == []} range={@range} />
        <p
          :if={@timeline.rows != []}
          id="teams-timeline-how"
          class="mt-2 text-xs text-muted-foreground"
        >
          A dot is the sessions of one {@timeline.bucket} in one team. A larger dot is more sessions. The columns on top add up the rows. Each row ends with the people of the team and their sessions per person in the range.
          <span :if={@timeline.markers != []}>The lines are changes from the Changes page.</span>
        </p>
      </.card>

      <.card id="person-numbers" title="Each person">
        <div
          :if={@filter}
          id="people-filter"
          class="mb-3 flex flex-wrap items-center gap-x-3 gap-y-1 rounded-xl bg-muted/50 p-3 text-sm"
        >
          <span class="font-medium">{@filter.label}: {people_text(length(@filter.names))}</span>
          <.link
            id="people-filter-clear"
            patch={path(Map.drop(@range.query, ~w(stage stage_team installed ran page)))}
            class="text-xs text-accent-ink hover:underline"
          >
            Show everyone
          </.link>
        </div>
        <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
          <Table.tools
            :if={@numbers != []}
            for="person-numbers-table"
            export="people"
            range={@range}
            total={@table.total}
          />
          <PeopleSections.outcomes_switch
            on={@outcomes}
            patch={path(PeopleSections.outcomes_query(@range.query, !@outcomes))}
          />
        </div>
        <PeopleSections.numbers_table
          rows={@number_rows}
          teams={@person_teams}
          outcomes={@outcomes}
          max={@max}
          sort={@table.sort}
          dir={@table.dir}
          href={&path(Map.merge(Map.delete(@range.query, "page"), %{"sort" => &1, "dir" => &2}))}
          range_query={DateRange.query(@range)}
        />
        <.empty :if={@numbers == []} range={@range} />
        <Table.pager
          :if={@numbers != []}
          id="person-numbers-pager"
          table={@table}
          range={@range}
        />
        <p class="mt-2 text-xs text-muted-foreground">
          "Show outcomes" adds the changes per human hour, the cost per change and the median size. The small bars compare each person with the largest value in the table.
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
    </Layouts.app>
    """
  end

  defp names_note("lapsed"),
    do:
      "Stopped using agents in the last #{Stages.window_text()}. A change of work, a tool Geared does not see or friction can cause this."

  defp names_note("not_started"),
    do: "No active day in the data. Access, setup or a tool Geared does not see can cause this."

  defp people_text(1), do: "1 person"
  defp people_text(n), do: "#{n} people"

  defp path(query), do: "/adoption?" <> URI.encode_query(query)

  # The list of the people of one stage count, with the other filters of
  # the page. With teams, the count of a team row.
  defp stage_path(range, teams?, team, stage) do
    query =
      range.query
      |> Map.drop(~w(stage stage_team installed ran page))
      |> Map.put("stage", stage)

    query = if teams?, do: Map.put(query, "stage_team", team || "none"), else: query
    path(query) <> "#person-numbers"
  end
end
