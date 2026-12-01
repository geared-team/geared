defmodule GearedWeb.PersonLive do
  @moduledoc """
  One person, as a coaching page. It follows the page anatomy of
  `docs/vision.md`:

  1. The answer: one sentence with the delivered changes of the person,
     their change, the spend and the human time.
  2. The coaching summary: the adoption stage with the active days of each
     week (`Geared.Analytics.Stages`), the three totals of the person,
     Delivered (with the reverted or failed count), Spend and Human time,
     with their change, then the changes per human hour and the cost per
     change next to the median of everyone, and the practices next to the
     same median (`Geared.Analytics.Practices`). The totals and the ratios
     are the cells of `GearedWeb.Review.period/5` for the person, the same
     function as the cards of the home page.
  3. What to change: the findings for the person.
  4. The changes per human hour week by week, as one line.
  5. Rows: their recent sessions and agent pull requests, their agent
     profile and their supervision load.

  The page has 3 charts: the active days, the practices and the weekly
  line. It ranks nobody: a median shows with its count of people, never
  with the values of other people.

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

  alias Geared.{Accounts, Activity, Analytics}
  alias Geared.Analytics.{People, Practices, Profile, SessionList, Stages}

  alias GearedWeb.{
    Freshness,
    Leverage,
    Metrics,
    PageAnswer,
    PeopleSections,
    PeopleViz,
    Review,
    Supervision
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
    %{range: range, person: person, who: who} = socket.assigns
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
        medians: fn -> People.medians(filters, team) end,
        practices: fn -> Practices.compare(filters, person, team) end,
        stage: fn ->
          Analytics.adoption(filters, [{person, team}]).persons[String.downcase(person)]
        end,
        weeks: fn -> People.trend(filters, trend_weeks(range)) end,
        profile: fn -> Profile.profile(filters) end,
        configs: fn -> Analytics.configs(filters) end,
        load_rows: fn -> load_rows(filters, period_label(range)) end,
        sessions: fn -> SessionList.list(filters, limit: 10) end,
        prs: fn -> filters |> Analytics.person_pull_requests() |> Enum.take(15) end
      })

    review = Review.period(filters, range_query, DateRange.label(range), period, data.extras)
    ratio = review.answers.ratio

    socket
    |> assign(Map.drop(data, [:extras]))
    |> assign(
      team: team,
      cells: hd(review.columns).cells,
      compared: period.previous != nil,
      answer: answer(who, period.overview.total, period.previous, range, filters),
      # Without changes per human hour, the answer says why, as on the
      # home page.
      hint: if(ratio.value == "–", do: ratio.sentence),
      # Without a GitHub token, Geared cannot know which changes merged, so
      # the page shows no changes per human hour, as the home page.
      github?: period.context.github != :no_token,
      findings: Enum.map(data.findings, &Leverage.with_range(&1, range_query))
    )
  end

  # "You delivered 12 changes with agents in the last 30 days, 20% more
  # than the 30 days before. Spend was $340.00 at API list price, and human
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

  defp people(1), do: "1 person"
  defp people(n), do: "#{n} people"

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
    assigns = assign(assigns, totals: @totals, ratios: @ratios)

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow={"Person#{if @team, do: " · #{@team}"}"}>
        {@person |> String.split("@") |> hd()}
        <:subtitle>
          <span class="text-xs">{@person}</span>
          <span id="who-can-see" class="mt-1 flex items-center gap-1.5 text-xs">
            <.icon name="hero-eye-micro" class="size-3.5 shrink-0" />
            {@who_can_see}
          </span>
        </:subtitle>
        <:actions>
          <.button navigate={~p"/adoption"} variant="ghost">
            <.icon name="hero-arrow-left-micro" class="size-4" /> Adoption
          </.button>
        </:actions>
      </.page_header>

      <PageAnswer.answer range={@range} compared={@compared} synced={@synced}>
        {@answer}
      </PageAnswer.answer>

      <section id="coaching" class="space-y-3">
        <div class="grid items-stretch gap-3 sm:grid-cols-2 lg:grid-cols-4">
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

          <.total
            :for={m <- @totals}
            id={"total-#{m}"}
            metric={m}
            cell={@cells[m]}
            extra={if(m == :deliveries, do: Review.escaped_line(@cells.escaped))}
          />
        </div>
        <p :if={@hint} id="totals-hint" class="text-sm text-muted-foreground">{@hint}</p>

        <div class="grid items-start gap-3 lg:grid-cols-3">
          <.card id="ratios" title={"Ratios next to #{median_of(@team)}"}>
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

      <Leverage.trim findings={@findings} title="What to change" synced={@synced} />

      <.card
        id="trend"
        title={"#{Metrics.name(:leverage)}: #{DateRange.trailing(@range, "#{trend_weeks(@range)} weeks")}"}
        synced={@synced}
      >
        <PeopleSections.trend :if={@github?} weeks={@weeks} />
        <p :if={!@github?} id="trend-hint" class="text-sm text-muted-foreground">{@hint}</p>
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

      <div class="grid gap-3">
        <.card id="prs" title="Agent pull requests" synced={@synced}>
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

      <.card id="supervision" title="Agent work by week">
        <Supervision.table id="supervision-table" first="Period" rows={@load_rows} />
        <Supervision.note />
      </.card>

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
  attr :extra, :string, default: nil, doc: "a line under the value"

  # One of the three totals of the person: the value, its change, a line
  # under it and the metric with its base.
  defp total(assigns) do
    ~H"""
    <div id={@id} class="flex min-w-0 flex-col rounded-2xl border border-border bg-card p-5">
      <div class="text-[11px] font-semibold uppercase tracking-[0.1em] text-accent-ink">
        {Metrics.name(@metric)}
      </div>
      <div class="mt-3 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span id={"#{@id}-value"} class="text-4xl font-bold leading-none tracking-tight">
          {Metrics.big(@metric, @cell.raw)}
        </span>
        <.change :if={@cell.change} id={"#{@id}-change"} change={@cell.change} />
      </div>
      <p :if={@extra} id={"#{@id}-extra"} class="mt-2 text-sm tabular-nums">{@extra}</p>
      <p id={"#{@id}-metric"} class="mt-auto pt-3 text-xs text-muted-foreground">
        {Metrics.label(@metric)}
      </p>
    </div>
    """
  end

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
