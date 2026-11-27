defmodule GearedWeb.PersonLive do
  @moduledoc """
  One person: their Leverage, Cost and Slip with the trend of each week,
  their agent profile, their supervision load with its trend, their
  session loom, their sessions and their agent pull requests. A member
  opens only their own page (`Geared.Accounts.analytics_filters/3`). The
  header names who can open the page (`Geared.Accounts.page_viewers/2`).
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Accounts, Activity, Analytics}
  alias Geared.Analytics.{People, Profile}
  alias GearedWeb.{Leverage, PeopleSections, Supervision, Viz}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(%{"person" => person} = params, _uri, socket) do
    authorize(socket, params, :person, &(&1 |> assign_person(person) |> load()))
  end

  defp assign_person(socket, person) do
    scope = socket.assigns.current_scope

    viewer =
      case scope do
        %{user: %{email: email}} -> email
        _ -> nil
      end

    viewers = Accounts.page_viewers(person, Analytics.person_teams(person))

    assign(socket,
      person: person,
      who: name(person, viewer),
      who_can_see: if(named?(viewers, scope), do: who_can_see(viewers, viewer))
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
    extra =
      Task.async(fn ->
        %{
          weeks: People.trend(filters, trend_weeks(range)),
          profile: Profile.profile(filters),
          configs: Analytics.configs(filters)
        }
      end)

    period = Analytics.period(filters)
    summary = Analytics.summary(filters)
    sessions = Analytics.loom(filters) |> Map.get(person, [])

    assign(socket,
      report:
        Leverage.report_data(
          filters,
          period,
          DateRange.query(socket.assigns.range),
          socket.assigns.who
        ),
      team:
        period.overview.teams |> Enum.map(& &1.team) |> Enum.reject(&is_nil/1) |> List.first(),
      since: filters.since,
      until: filters.until,
      loom: [{person, sessions}],
      load_rows: load_rows(filters, period_label(range)),
      sessions: summary.recent_sessions,
      prs: Analytics.person_pull_requests(filters) |> Enum.take(15)
    )
    |> assign(Task.await(extra, :infinity))
  end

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

      <Leverage.report report={@report} />

      <section id="trend" class="space-y-3">
        <h2 class="text-[11px] font-semibold uppercase tracking-[0.1em] text-muted-foreground">
          {DateRange.trailing_title(@range, "#{trend_weeks(@range)} weeks")}
        </h2>
        <PeopleSections.trend weeks={@weeks} />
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

      <.card id="loom" title="Sessions">
        <Viz.loom id="person-loom" rows={@loom} since={@since} until={@until} labels={false} />
        <p class="mt-2 text-xs text-muted-foreground">
          Each thread is a session, stacked when sessions run in parallel. Ticks are commits, diamonds are links to pull requests that merged.
        </p>
      </.card>

      <div class="grid gap-3 xl:grid-cols-2">
        <.card id="recent" title="Recent sessions">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Session</.th>
                <.th>Agent</.th>
                <.th>Last seen</.th>
                <.th numeric>Cost, USD</.th>
                <.th numeric>Commits</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={s <- Enum.take(@sessions, 12)} class="border-t border-border">
                <td class="py-2 pr-4">
                  <.link
                    navigate={~p"/sessions/#{s.session_id}?#{DateRange.query(@range)}"}
                    class="font-mono text-xs hover:text-accent-ink"
                  >
                    {String.slice(s.session_id, 0, 8)}
                  </.link>
                </td>
                <td class="py-2 pr-4 text-sm">{agent_label(s.agent)}</td>
                <td class="py-2 pr-4 text-muted-foreground">{ago(s.last_seen)}</td>
                <td class="py-2 pr-4 text-right tabular-nums">
                  {if s.cost, do: usd(s.cost), else: "–"}
                </td>
                <td class="py-2 text-right tabular-nums">{int(s.commits)}</td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@sessions == []} />
        </.card>

        <.card id="prs" title="Agent pull requests">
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
