defmodule GearedWeb.OverviewLive do
  @moduledoc """
  The home page: three answers (Ratio, Friction, Slip) for the period, by
  team, and the findings that point at something to change.
  """

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics, Outcomes}
  alias GearedWeb.{Answers, Viz}

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"all", "All time", nil}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    team = if params["team"] in [nil, ""], do: nil, else: params["team"]
    authorize(socket, params, :team, &(&1 |> assign(range: range, team: team) |> load()))
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()
    first = Analytics.first_time()

    since =
      if days,
        do: DateTime.add(now, -days * 86_400),
        else: first || DateTime.add(now, -30 * 86_400)

    filters = Map.merge(socket.assigns.access, %{since: since, until: now})
    overview = Analytics.overview(filters)

    # A change needs data for the whole previous period.
    previous =
      if days && first && DateTime.compare(first, DateTime.add(since, -days * 86_400)) != :gt,
        do:
          Analytics.overview(%{
            filters
            | since: DateTime.add(since, -days * 86_400),
              until: since
          }).total

    context = %{github: Outcomes.status(), coverage: overview.coverage}

    assign(socket,
      overview: overview,
      answers: Answers.answers(overview.total, previous, context),
      findings: Analytics.findings(filters),
      trails: Analytics.leverage_trail(filters),
      attention: Analytics.attention(filters),
      work_types: Analytics.work_types(filters),
      flow: Analytics.spend_flow(filters),
      teams: Analytics.teams(socket.assigns.current_scope.teams)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Overview">
        Leverage, measured
        <:subtitle>
          What the agents delivered for the human attention and the money they took, and whether it lasted.
        </:subtitle>
      </.page_header>

      <div id="filters" class="flex flex-wrap items-center gap-2">
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/?#{params(key, @team)}"}
          >
            {label}
          </.pill>
        </.pill_group>
        <.pill_group :if={@teams != []}>
          <.pill
            :for={team <- [nil | @teams]}
            active={team == @team}
            patch={~p"/?#{params(@range, team)}"}
          >
            {team || "All teams"}
          </.pill>
        </.pill_group>
      </div>

      <section id="answers" class="grid gap-3 lg:grid-cols-3">
        <.answer
          id="ratio"
          label="Ratio"
          question="How much do agents deliver per hour of human attention?"
          answer={@answers.ratio}
        />
        <.answer
          id="friction"
          label="Friction"
          question="What does each delivered change cost?"
          answer={@answers.friction}
        />
        <.answer
          id="slip"
          label="Slip"
          question="Does what the agents deliver last?"
          answer={@answers.slip}
        />
      </section>

      <div class="grid gap-3 xl:grid-cols-2">
        <.card id="leverage" title="Leverage map: last 4 weeks">
          <Viz.leverage_map id="leverage-map" trails={@trails} />
          <p class="mt-2 text-xs text-muted-foreground">
            Each dot is a team in one week: human hours across, merged changes up. The rays are ratios: a team on a steeper ray gets more changes from each hour. The largest dot is this week.
          </p>
        </.card>
        <.card id="flow" title="Where the money went">
          <Viz.spend_flow id="spend-flow" flow={@flow} />
          <p class="mt-2 text-xs text-muted-foreground">
            All agent spend of the period, followed to the code that is still in the default branch. The cost of a session is split evenly across its pull requests.
          </p>
        </.card>
      </div>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="attention" title="Human attention">
          <.rows rows={[
            {"Prompts", "#{@attention.prompts}", nil, nil},
            {"Short prompts (under #{Geared.Analytics.Attention.short_threshold()} characters)",
             "#{@attention.short_prompts}", share_label(@attention.short_prompts, @attention.prompts),
             nil},
            {"Approvals by hand", "#{@attention.approvals}",
             if(@attention.approvals_per_session,
               do: "#{Float.round(@attention.approvals_per_session, 1)} / session"
             ), nil},
            {"Agents waiting for a person",
             if(@attention.waits > 0, do: "#{Float.round(@attention.wait_hours, 1)} h", else: "–"),
             if(@attention.median_wait_seconds,
               do: "median #{duration(@attention.median_wait_seconds)}"
             ), nil}
          ]} />
          <p class="mt-3 text-xs text-muted-foreground">
            A short prompt such as "continue" is a push to an agent that stopped. Waiting is the time from the end of a turn to the next prompt, from the Stop hook, up to 15 minutes each.
          </p>
        </.card>
        <.card id="work-types" title="What the sessions did">
          <.rows rows={
            for w <- @work_types do
              {String.capitalize(w.type), "#{w.sessions} sessions",
               if(w.spend, do: usd(w.spend), else: "–"), nil}
            end
          } />
          <.empty :if={@work_types == []} />
          <p class="mt-3 text-xs text-muted-foreground">
            From the tool calls of each session: code edits or commits, web reads (research), shell commands (operations), file reads only (reading), or no tools (chat).
          </p>
        </.card>
      </div>

      <.card id="trim" title="Trim: what to change">
        <ul :if={@findings != []} class="divide-y divide-border">
          <li :for={f <- @findings} id={"finding-#{f.id}"} class="flex items-start gap-3 py-3">
            <.icon name="hero-wrench-screwdriver" class="mt-0.5 size-4 shrink-0 text-accent-ink" />
            <div class="min-w-0 flex-1">
              <p class="font-medium">{f.title}</p>
              <p class="text-sm text-muted-foreground">{f.detail}</p>
            </div>
            <.link
              navigate={f.link}
              class="shrink-0 font-mono text-xs uppercase tracking-wider text-muted-foreground hover:text-accent-ink"
            >
              See data
            </.link>
          </li>
        </ul>
        <.empty :if={@findings == []}>Nothing to trim in this period.</.empty>
      </.card>

      <.card id="by-team" title="By team">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Team</.th>
                <.th numeric>Delivered</.th>
                <.th numeric>Human hours</.th>
                <.th numeric>Per hour</.th>
                <.th numeric>Spend, USD</.th>
                <.th numeric>Per change, USD</.th>
                <.th numeric>Survival</.th>
                <.th numeric>Rework</.th>
              </tr>
            </thead>
            <tbody class="font-mono text-xs">
              <tr :for={t <- @overview.teams} class="border-t border-border">
                <td class="py-2.5 pr-4 font-sans text-sm">{t.team || "no team.name"}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{t.deliveries}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {dash(t.human_hours > 0 && Float.round(t.human_hours, 1))}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {dash(t.ratio && Float.round(t.ratio, 1))}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {if t.spend > 0, do: usd(t.spend), else: "–"}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {if t.spend_per_delivery, do: usd(t.spend_per_delivery), else: "–"}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{pct(t.survival)}</td>
                <td class="py-2.5 text-right tabular-nums">{pct(t.rework)}</td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@overview.teams == []} />
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          A delivery is an agent pull request merged in the period. Human hours are Claude Code active time. Spend per change divides all agent spend by the merged changes, so work that did not ship counts too.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :question, :string, required: true
  attr :answer, :map, required: true

  defp answer(assigns) do
    ~H"""
    <div id={@id} class="flex min-w-0 flex-col rounded-2xl border border-border bg-card p-5">
      <div class="font-mono text-[11px] uppercase tracking-[0.16em] text-accent-ink">{@label}</div>
      <p class="mt-1 text-sm text-muted-foreground">{@question}</p>
      <div class="mt-4 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span class="font-display text-5xl font-extrabold leading-none tabular-nums [font-stretch:75%]">
          {@answer.value}
        </span>
        <span
          :if={@answer.delta}
          title="Change from the previous period"
          class={[
            "rounded-md px-1.5 py-0.5 font-mono text-[11px] tabular-nums",
            tone(elem(@answer.delta, 1))
          ]}
        >
          {elem(@answer.delta, 0)}
        </span>
      </div>
      <p class="mt-4 text-sm">{@answer.sentence}</p>
      <p :if={@answer[:caveat]} class="mt-3 flex gap-2 text-xs text-warning">
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />{@answer.caveat}
      </p>
    </div>
    """
  end

  defp tone(:good), do: "bg-success/15 text-success"
  defp tone(:bad), do: "bg-warning/15 text-warning"
  defp tone(:neutral), do: "bg-muted text-muted-foreground"

  defp params(range, team),
    do: %{range: range, team: team} |> Map.reject(fn {_, v} -> is_nil(v) end)

  defp dash(v) when v in [nil, false], do: "–"
  defp dash(v), do: v

  defp pct(nil), do: "–"
  defp pct(share), do: "#{round(share * 100)}%"
end
