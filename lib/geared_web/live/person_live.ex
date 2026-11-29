defmodule GearedWeb.PersonLive do
  @moduledoc """
  One person. The page opens with a coaching summary: the adoption stage
  with the active days of each week (`Geared.Analytics.Stages`), the
  practices next to the team median (`Geared.Analytics.Practices`) and
  Trim. Then their Leverage, Cost and Slip with the trend of each week,
  their agent profile, their supervision load with its trend, their
  session loom, their sessions and their agent pull requests. A member
  opens only their own page (`Geared.Accounts.analytics_filters/3`). The
  header names who can open the page (`Geared.Accounts.page_viewers/2`).

  The person can offer help with a practice on their own page. Each view
  of the page by someone other than the person is logged once for each
  mount, and the person and the admins see the views of the last 30 days.
  An install without users has neither.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Accounts, Activity, Analytics}
  alias Geared.Analytics.{People, Practices, Profile, SessionList, Stages}
  alias GearedWeb.{Leverage, Metrics, PeopleSections, PeopleViz, Supervision, Viz}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(%{"person" => person} = params, _uri, socket) do
    authorize(socket, params, :person, &(&1 |> assign_person(person) |> log_view() |> load()))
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

    viewers = Accounts.page_viewers(person, Analytics.person_teams(person))
    own = viewer != nil and Accounts.same_person?(viewer, person)

    assign(socket,
      person: person,
      who: name(person, viewer),
      who_can_see: if(named?(viewers, scope), do: who_can_see(viewers, viewer)),
      users: viewer != nil,
      own: own,
      helping: if(own, do: Accounts.helper_practices(scope), else: []),
      views:
        if(own or (viewer != nil and scope.role == "admin"),
          do: Accounts.page_views(person, DateTime.add(DateTime.utc_now(), -30 * 86_400))
        )
    )
  end

  # The line shows only to the people that it names. A lead of another team
  # opens the page without data, and the line would tell them the teams of
  # the person.
  defp named?(:everyone, _scope), do: true
  defp named?(_viewers, %{role: "admin"}), do: true

  defp named?(%{person: person, leads: leads}, %{user: %{email: email}}),
    do: email in [person | Enum.flat_map(leads, &elem(&1, 1))]

  # "you" for the viewer, else the name before the @.
  defp name(email, email), do: "you"
  defp name(email, _viewer), do: email |> String.split("@") |> hd()

  defp who_can_see(:everyone, _viewer), do: "everyone with access to this server"

  defp who_can_see(%{person: person, leads: leads}, viewer) do
    leads =
      for {team, emails} <- leads do
        role = if match?([_], emails), do: "lead", else: "leads"
        "the #{role} of #{team} (#{Enum.map_join(emails, ", ", &name(&1, viewer))})"
      end

    case Enum.map(List.wrap(person), &name(&1, viewer)) ++ leads ++ ["the admins"] do
      [one] -> one
      parts -> Enum.join(Enum.drop(parts, -1), ", ") <> " and " <> List.last(parts)
    end
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    range = socket.assigns.range
    person = socket.assigns.person
    filters = DateRange.filters(range, socket.assigns.access)
    # The trend and the profile run next to the other sections.
    period = Analytics.period(filters)

    team =
      period.overview.teams |> Enum.map(& &1.team) |> Enum.reject(&is_nil/1) |> List.first()

    extra =
      Task.async(fn ->
        %{
          weeks: People.trend(filters, trend_weeks(range)),
          profile: Profile.profile(filters),
          configs: Analytics.configs(filters),
          practices: Practices.compare(filters, person, team),
          team_cost: People.team_cost(filters, team)
        }
      end)

    sessions = Analytics.loom(filters) |> Map.get(person, [])

    assign(socket,
      report:
        Leverage.report_data(
          filters,
          period,
          DateRange.query(socket.assigns.range),
          socket.assigns.who
        ),
      team: team,
      total: period.overview.total,
      stage: Analytics.adoption(filters, [{person, team}]).persons[String.downcase(person)],
      since: filters.since,
      until: filters.until,
      loom: [{person, sessions}],
      load_rows: load_rows(filters, period_label(range)),
      sessions: SessionList.list(filters, limit: 10),
      prs: Analytics.person_pull_requests(filters) |> Enum.take(15)
    )
    |> assign(Task.await(extra, :infinity))
  end

  defp stage_text(%{stage: stage, days: days}) when stage in ~w(tried occasional regular daily),
    do:
      "#{days} active #{if days == 1, do: "day", else: "days"} in the #{Stages.window_days()} days to the end of the range."

  defp stage_text(%{stage: "lapsed"}),
    do:
      "Stopped using agents in the last #{Stages.window_days()} days. A change of work, a tool Geared does not see or friction can cause this."

  defp stage_text(%{stage: "not_started"}), do: "No active day in the data."

  defp missing("plan"), do: "no turn has a permission mode."
  defp missing("subagents"), do: "the sessions send no model requests."
  defp missing(key) when key in ~w(skill mcp), do: "the sessions send no tool calls."
  defp missing("parallel"), do: "the sessions have no human turns."

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow={"Person#{if @team, do: " · #{@team}"}"}>
        {@person |> String.split("@") |> hd()}
        <:subtitle>
          <span class="text-xs">{@person}</span>
          <span :if={@who_can_see} id="who-can-see" class="mt-1 flex items-center gap-1.5 text-xs">
            <.icon name="hero-eye-micro" class="size-3.5 shrink-0" />
            Who can see this page: {@who_can_see}.
          </span>
        </:subtitle>
        <:actions>
          <.button navigate={~p"/people"} variant="ghost">
            <.icon name="hero-arrow-left-micro" class="size-4" /> People
          </.button>
        </:actions>
      </.page_header>

      <section id="coaching" class="grid items-start gap-3 lg:grid-cols-3">
        <.card
          id="stage"
          title={"Adoption stage: #{DateRange.trailing(@range, "#{Stages.window_days()} days")}"}
        >
          <div class="flex items-center gap-3">
            <span id="stage-label" class="text-3xl font-bold tracking-tight">
              {Stages.label(@stage.stage)}
            </span>
            <PeopleViz.sparkline id="stage-spark" weeks={@stage.weekly} />
          </div>
          <p class="mt-3 text-sm">{stage_text(@stage)}</p>
          <p class="mt-2 text-xs text-muted-foreground">
            The bars show the active days of each of the last 8 weeks. An active day has a human prompt in an interactive session or a permission prompt answered by hand.
          </p>
        </.card>

        <.card id="practices" title="Practices next to the team median" class="lg:col-span-2">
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
                Team median: {if(row.median,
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
            The share of the interactive sessions{if(@team, do: " in #{@team}")} with each practice, of the sessions that send the signal. The dot is {@who}, the line is the team median. The team median is over the people of the team with a share. Plan mode needs the Geared hook. A parallel session overlaps with another session in human time.
            <span :if={@own}>
              Select "Offer help" to show your name in the list of people who offer help with a practice.
            </span>
            <span :if={!@users}>
              This install has no user accounts, so people cannot offer help and Geared keeps no access log.
            </span>
          </p>
        </.card>
      </section>

      <Leverage.trim findings={@report.findings} synced={@report.synced} />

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

      <Leverage.report report={@report} trim={false}>
        <:after_answers>
          <p id="cost-median" class="text-sm text-muted-foreground">
            Cost is an estimate at API list prices, next to the delivered work: {usd(@total.spend)} for {@total.deliveries} deliveries.
            <%= if @team_cost.median do %>
              The team median is {usd(@team_cost.median)} per delivered change, from {@team_cost.people} people with a delivery.
            <% else %>
              There is no team median: the person has no team, or the team has no delivery in this period.
            <% end %>
          </p>
        </:after_answers>
      </Leverage.report>

      <section id="trend" class="space-y-3">
        <h2 class="text-[11px] font-semibold uppercase tracking-[0.1em] text-muted-foreground">
          {DateRange.trailing_title(@range, "#{trend_weeks(@range)} weeks")}
        </h2>
        <PeopleSections.trend weeks={@weeks} />
        <GearedWeb.Freshness.pull_requests_line id="trend-synced" data={@report.synced} />
      </section>

      <.card id="profile" title="Agent profile">
        <PeopleSections.profile profile={@profile} configs={@configs} />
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

      <.card id="supervision" title="Supervision load">
        <Supervision.table id="supervision-table" first="Period" rows={@load_rows} />
        <Supervision.note />
      </.card>

      <.card id="loom" title="Sessions" synced={@report.synced}>
        <Viz.loom id="person-loom" rows={@loom} since={@since} until={@until} labels={false} />
        <p class="mt-2 text-xs text-muted-foreground">
          Each thread is a session, stacked when sessions run in parallel. Ticks are commits, diamonds are links to pull requests that merged.
        </p>
      </.card>

      <.card id="recent" title="Recent sessions">
        <GearedWeb.SessionsLive.sessions_table
          id="recent-table"
          rows={@sessions.rows}
          range={@range}
        />
        <p class="mt-3">
          <.button
            id="all-sessions"
            navigate={~p"/sessions?#{Map.put(DateRange.query(@range), :person, @person)}"}
          >
            All {@sessions.total} sessions <.icon name="hero-arrow-right-micro" class="size-4" />
          </.button>
        </p>
      </.card>

      <div class="grid gap-3">
        <.card id="prs" title="Agent pull requests" synced={@report.synced}>
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Pull request</.th>
                <.th>State</.th>
                <.th numeric>Lines</.th>
                <.th numeric>Survival</.th>
              </tr>
            </thead>
            <tbody>
              <tr :for={pr <- @prs} class="border-t border-border">
                <td class="py-2 pr-4">
                  <a
                    href={pr.url}
                    target="_blank"
                    rel="noopener"
                    class="text-xs hover:text-accent-ink"
                  >
                    {pr.repo}#{pr.number}
                  </a>
                </td>
                <td class="py-2 pr-4 text-[11px] font-semibold uppercase tracking-[0.08em]">
                  {pr.state}
                </td>
                <td class="py-2 pr-4 text-right text-xs tabular-nums">
                  +{pr.additions || 0}
                </td>
                <td class="py-2 text-right text-xs tabular-nums">
                  {if pr.surviving_lines && pr.additions && pr.additions > 0,
                    do: "#{round(pr.surviving_lines / pr.additions * 100)}%",
                    else: "–"}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@prs == []}>No agent pull requests yet.</.empty>
        </.card>
      </div>
    </Layouts.app>
    """
  end

  # The period of the page in bold, then each of the last 8 weeks, newest
  # first.
  # The weeks of the range, at least 8 for a trend and at most 26.
  defp trend_weeks(range),
    do: range |> DateRange.days() |> Kernel./(7) |> ceil() |> max(8) |> min(26)

  defp period_label(%{key: "custom"} = range), do: DateRange.label(range)
  defp period_label(%{days: days}), do: "Last #{days} days"

  defp load_rows(filters, label) do
    trend =
      for {until, row} <- Analytics.supervision_trend(filters) do
        label = "Week to #{Calendar.strftime(until, "%b %-d")}"
        {label, nil, false, row}
      end

    [{label, nil, true, filters |> Analytics.supervision() |> List.first()}] ++
      Enum.reverse(trend)
  end
end
