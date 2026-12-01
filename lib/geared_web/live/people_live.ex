defmodule GearedWeb.PeopleLive do
  @moduledoc """
  The adoption page at `/adoption`: who uses the agents, and how? It
  follows the page anatomy of `docs/vision.md`:

  1. The question, as the title.
  2. The answer: the active people with their change, and the people in
     the regular or daily stage (`GearedWeb.Answers.adoption/5`). One
     freshness line.
  3. Breakdown: the active people per week and the adoption stages, and
     the numbers by team when the org uses teams.
  4. Rows: the numbers of each person, with the stage and small bars for
     the human time and the deliveries, with pages and a CSV export.
  5. The people who offer help.

  Only a lead or an admin opens the page: a member goes to their own
  person page. The table sorts by name until the viewer picks a column, so
  the page does not open on a rank.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Accounts, Activity, Analytics}
  alias Geared.Analytics.{People, Practices, Stages}
  alias GearedWeb.{Answers, Charts, PageAnswer, PeopleSections, Table}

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

    authorize(socket, params, :person, fn socket ->
      case socket.assigns.access.person do
        nil ->
          socket
          |> assign(team: team, table: table(params))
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
    p = Analytics.people(filters)
    adoption = Analytics.adoption(filters, for(r <- p.people, r.person, do: {r.person, r.team}))
    numbers = Task.await(numbers, :infinity)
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
          range,
          filters
        ),
      compared: previous != nil,
      number_rows: number_rows,
      table: table,
      p: p,
      adoption: adoption,
      # Without teams, the by team tables have one row for everyone.
      habit_rows: if(teams?, do: adoption.teams, else: [adoption.everyone]),
      helpers: if(Accounts.users?(), do: Accounts.helpers(filters.teams)),
      weeks: Enum.map(p.weekly, &elem(&1, 0)),
      weekly: Map.new(p.weekly, fn {w, n} -> {{w, "people"}, n} end),
      person_teams: if(teams?, do: Map.new(p.people, &{&1.person, &1.team})),
      max: %{
        "deliveries" => numbers |> Enum.map(& &1.deliveries) |> Enum.max(fn -> 0 end),
        "hours" => numbers |> Enum.map(& &1.human_hours) |> Enum.max(fn -> 0 end)
      },
      numbers: numbers
    )
  end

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

      <div class="grid items-start gap-3 lg:grid-cols-2">
        <.card id="weekly" title="Active people per week">
          <Charts.stacked_columns
            id="chart-weekly"
            buckets={@weeks}
            series={[{"people", "People", "var(--chart-2)"}]}
            values={@weekly}
            format={&int/1}
            integer
            bucket_label={&Calendar.strftime(&1, "%b %-d")}
          />
          <p class="mt-2 text-xs text-muted-foreground">
            People with at least one session in each week.
          </p>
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
          <p id="habit-line" class="mt-3 text-xs text-muted-foreground">
            A stage counts the days on which each person worked with an agent.
          </p>
          <.how id="habit-how" summary="How are stages counted?">
            <p>
              An active day has a human prompt in an interactive session or a permission prompt answered by hand. Agent work alone does not count. The stages count the active days of each person in the {Stages.window_days()} days to the end of the range: {Stages.cuts_text()}.
            </p>
            <p>
              Lapsed: active before, but not in these {Stages.window_days()} days. Not started: no active day in the stored data. When a holiday region is set, a public holiday without activity does not count as one of the {Stages.window_days()} days.
            </p>
            <p>
              Coverage: the people on the team roster in the regular or daily stage, divided by the roster. An admin sets the roster on the admin page. Only admins and leads see the names. Stage rules version {Stages.version()}.
            </p>
          </.how>
        </.card>
      </div>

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

      <.card id="person-numbers" title="The numbers of each person">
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
          stages={@adoption.persons}
          max={@max}
          sort={@table.sort}
          dir={@table.dir}
          href={&~p"/adoption?#{Map.merge(params(@range, @team), %{sort: &1, dir: &2})}"}
          range_query={DateRange.query(@range)}
        />
        <.empty :if={@numbers == []} />
        <Table.pager
          :if={@numbers != []}
          id="person-numbers-pager"
          table={@table}
          range={@range}
        />
        <p class="mt-2 text-xs text-muted-foreground">
          The stage uses the {Stages.window_days()} days to the end of the range, and its bars show the active days of each of the last 8 weeks. The small bars compare each person with the largest value in the table.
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
      "Stopped using agents in the last #{Stages.window_days()} days. A change of work, a tool Geared does not see or friction can cause this."

  defp names_note("not_started"),
    do: "No active day in the data. Access, setup or a tool Geared does not see can cause this."

  defp params(range, team) do
    range
    |> DateRange.query()
    |> Map.merge(%{team: team})
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end
end
