defmodule GearedWeb.PersonLive do
  @moduledoc """
  One person: their Leverage, Cost and Slip with the trend of each week,
  their agent profile, their supervision load with its trend, their
  session loom, their sessions and their agent pull requests. A member
  opens only their own page (`Geared.Accounts.analytics_filters/3`).
  """

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{People, Profile}
  alias GearedWeb.{Leverage, PeopleSections, Supervision, Viz}

  @ranges [{"7d", "7 days", 7}, {"14d", "14 days", 14}, {"30d", "30 days", 30}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges)}
  end

  @impl true
  def handle_params(%{"person" => person} = params, _uri, socket) do
    range = DateRange.parse(params, @ranges, "14d")
    authorize(socket, params, :person, &(&1 |> assign(person: person, range: range) |> load()))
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
          weeks: People.trend(filters),
          profile: Profile.profile(filters),
          configs: Analytics.configs(filters)
        }
      end)

    period = Analytics.period(filters)
    summary = Analytics.summary(filters)
    sessions = Analytics.loom(filters) |> Map.get(person, [])

    assign(socket,
      report: Leverage.report_data(filters, period),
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
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow={"Person#{if @team, do: " · #{@team}"}"}>
        {@person |> String.split("@") |> hd()}
        <:subtitle><span class="text-xs">{@person}</span></:subtitle>
        <:actions>
          <.button navigate={~p"/people"} variant="ghost">
            <.icon name="hero-arrow-left-micro" class="size-4" /> People
          </.button>
        </:actions>
      </.page_header>

      <div>
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range.key}
            patch={~p"/people/#{@person}?#{%{range: key}}"}
          >
            {label}
          </.pill>
          <.date_range range={@range} />
        </.pill_group>
      </div>

      <Leverage.report report={@report} />

      <section id="trend" class="space-y-3">
        <h2 class="text-[11px] font-semibold uppercase tracking-[0.1em] text-muted-foreground">
          The last 8 weeks
        </h2>
        <PeopleSections.trend weeks={@weeks} />
      </section>

      <.card id="profile" title="Agent profile">
        <PeopleSections.profile profile={@profile} configs={@configs} />
      </.card>

      <p>
        <.button navigate={~p"/context?#{%{person: @person}}"} variant="outline">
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
                    navigate={~p"/sessions/#{s.session_id}"}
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
                <td class="py-2 text-right tabular-nums">{int(s.measures["commits"])}</td>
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
