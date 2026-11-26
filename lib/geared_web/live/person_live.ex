defmodule GearedWeb.PersonLive do
  @moduledoc """
  One person: their Ratio, Friction and Slip, their session loom, their
  sessions and their agent pull requests.
  """

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics, Outcomes}
  alias GearedWeb.{Answers, Viz}

  @ranges [{"7d", "7 days", 7}, {"14d", "14 days", 14}, {"30d", "30 days", 30}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges)}
  end

  @impl true
  def handle_params(%{"person" => person} = params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "14d"
    authorize(socket, params, :person, &(&1 |> assign(person: person, range: range) |> load()))
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()
    since = DateTime.add(now, -days * 86_400)
    person = socket.assigns.person
    filters = Map.merge(socket.assigns.access, %{since: since, until: now})
    overview = Analytics.overview(filters)

    previous =
      Analytics.overview(%{filters | since: DateTime.add(since, -days * 86_400), until: since}).total

    context = %{github: Outcomes.status(), coverage: overview.coverage}
    summary = Analytics.summary(filters)
    sessions = Analytics.loom(filters) |> Map.get(person, [])

    assign(socket,
      answers: Answers.answers(overview.total, previous, context),
      team: overview.teams |> Enum.map(& &1.team) |> Enum.reject(&is_nil/1) |> List.first(),
      since: since,
      until: now,
      loom: [{person, sessions}],
      sessions: summary.recent_sessions,
      prs: Analytics.person_pull_requests(filters) |> Enum.take(15)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow={"Person#{if @team, do: " · #{@team}"}"}>
        {@person |> String.split("@") |> hd()}
        <:subtitle><span class="font-mono text-xs">{@person}</span></:subtitle>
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
            active={key == @range}
            patch={~p"/people/#{@person}?#{%{range: key}}"}
          >
            {label}
          </.pill>
        </.pill_group>
      </div>

      <section id="answers" class="grid gap-3 lg:grid-cols-3">
        <.answer id="ratio" label="Ratio" answer={@answers.ratio} />
        <.answer id="friction" label="Friction" answer={@answers.friction} />
        <.answer id="slip" label="Slip" answer={@answers.slip} />
      </section>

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
            <tbody class="font-mono text-xs">
              <tr :for={s <- Enum.take(@sessions, 12)} class="border-t border-border">
                <td class="py-2 pr-4">
                  <.link navigate={~p"/sessions/#{s.session_id}"} class="hover:text-accent-ink">
                    {String.slice(s.session_id, 0, 8)}
                  </.link>
                </td>
                <td class="py-2 pr-4 font-sans text-sm">{agent_label(s.agent)}</td>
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
                    class="font-mono text-xs hover:text-accent-ink"
                  >
                    {pr.repo}#{pr.number}
                  </a>
                </td>
                <td class="py-2 pr-4 font-mono text-[10px] uppercase tracking-wider">{pr.state}</td>
                <td class="py-2 pr-4 text-right font-mono text-xs tabular-nums">
                  +{pr.additions || 0}
                </td>
                <td class="py-2 text-right font-mono text-xs tabular-nums">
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

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :answer, :map, required: true

  defp answer(assigns) do
    ~H"""
    <div id={@id} class="min-w-0 rounded-2xl border border-border bg-card p-5">
      <div class="font-mono text-[11px] uppercase tracking-[0.16em] text-accent-ink">{@label}</div>
      <div class="mt-3 flex flex-wrap items-baseline gap-x-3">
        <span class="font-display text-4xl font-extrabold leading-none tabular-nums [font-stretch:75%]">
          {@answer.value}
        </span>
        <span :if={@answer.delta} class="font-mono text-[11px] text-muted-foreground">
          {elem(@answer.delta, 0)}
        </span>
      </div>
      <p class="mt-3 text-sm">{@answer.sentence}</p>
    </div>
    """
  end
end
