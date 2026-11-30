defmodule GearedWeb.HomeLive do
  @moduledoc """
  The home page answers one question: are the agents paying off? It
  follows the page anatomy of `docs/vision.md`:

  1. The question, as the title.
  2. The answer: one sentence (`GearedWeb.Answers.overall/2`) and the
     three numbers, Leverage, Cost and Slip, with their change, base counts
     and low confidence label. One freshness line for the page.
  3. Signals: the verdicts that passed a gate (`GearedWeb.Review`).
  4. Focus: the top 3 trim findings, with a link to all of them.
  5. Breakdown: the Leverage map with a dot for each person, the three
     numbers week by week, and the numbers by team when an admin made
     teams (`Geared.Accounts.teams?/0`).
  6. Rows: the metrics of the registry for the window, or for 3 calendar
     months side by side (`view=month`), with "Copy as text".

  The page loads again after an ingest, but the alert signals and the
  month view load only with the params, because the silent source rule
  reads the raw events.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Accounts, Activity, Analytics}
  alias Geared.Analytics.{Allocation, Overview, People}
  alias GearedWeb.{Answers, CostViz, Leverage, Metrics, PeopleSections, PeopleViz, Review, Table}

  @focus 3

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      assign(socket,
        view: if(params["view"] == "month", do: :month, else: :period),
        all_findings?: params["findings"] == "all"
      )

    authorize(socket, params, :team, &load(&1, true))
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket, false)}

  # `full?` also loads the alert signals and the month view. A page without
  # its data gets no ingest (`GearedWeb.DateRange`), so a reload always
  # follows a full load.
  defp load(socket, full?) do
    %{range: range, access: access, view: view} = socket.assigns
    filters = DateRange.filters(range, access)
    range_query = DateRange.query(range)

    once =
      if full?,
        do: %{
          alerts: fn -> Review.alert_signals(filters, range_query) end,
          months: fn -> if view == :month, do: Review.months(filters, range.to) end
        },
        else: %{}

    first =
      Analytics.concurrently(
        Map.merge(once, %{
          period: fn -> Analytics.period(filters) end,
          extras: fn -> Review.extras(filters) end,
          synced: fn -> GearedWeb.Freshness.pull_requests() end,
          teams?: fn -> Accounts.teams?() end,
          no_data?: fn -> is_nil(Analytics.first_time()) end
        })
      )

    period = first.period

    # The findings reuse the tool calls of the metrics.
    second =
      Analytics.concurrently(%{
        findings: fn ->
          Analytics.findings(filters, period.overview, "people", first.extras.now.tools)
        end,
        people: fn ->
          filters
          |> Overview.by_person(period.human[{filters.since, filters.until}])
          |> Enum.map(&Map.put(&1, :small, People.small_sample(&1)))
        end
      })

    review = Review.period(filters, range_query, DateRange.label(range), period, first.extras)
    overview = period.overview
    teams = Allocation.split(overview.teams, overview.total.spend, & &1.team, & &1.spend)

    socket
    |> assign(Map.take(first, [:alerts, :months]))
    |> assign(
      no_data?: first.no_data?,
      synced: first.synced,
      teams?: first.teams?,
      review: review,
      overall: Answers.overall(review.answers, review.compared),
      links: Leverage.links(filters, range_query),
      findings: Enum.map(second.findings, &Leverage.with_range(&1, range_query)),
      people: visible_people(second.people, access.visible),
      weeks: weeks(overview.total.days, period.previous && period.previous.days),
      teams: teams,
      # The team rows end with the row of the spend without a team.
      team_rows: teams.rows ++ [Enum.find(overview.teams, &is_nil(&1.team)) || unassigned(teams)]
    )
    |> then(&assign(&1, markdown: markdown(&1.assigns)))
  end

  # A member sees only their own dot. Admins and leads see every person of
  # their teams.
  defp visible_people(rows, :all), do: rows
  defp visible_people(rows, visible), do: Enum.filter(rows, &(&1.person in visible))

  @doc """
  The weeks of the week by week chart, oldest first, from the day rows of
  the period and of the period before (`total.days` of
  `Geared.Analytics.overview/2`). The days group into weeks back from the
  newest day, and only whole weeks show. A day at the edge of both periods
  adds up. Each week has its last day, its three numbers (nil without a
  base) and whether each number is low confidence.
  """
  def weeks(days, previous_days) do
    few = &(&1 < Metrics.low_confidence_events())

    ((days || []) ++ (previous_days || []))
    |> Enum.group_by(& &1.day)
    |> Enum.map(fn {day, rows} ->
      Enum.reduce(rows, %{day: day}, fn r, acc ->
        Map.merge(acc, Map.drop(r, [:day]), fn _k, a, b -> a + b end)
      end)
    end)
    |> Enum.sort_by(& &1.day, {:desc, Date})
    |> Enum.chunk_every(7, 7, :discard)
    |> Enum.reverse()
    |> Enum.map(fn week ->
      sum = &Enum.sum_by(week, fn d -> Map.fetch!(d, &1) end)
      {deliveries, interactive, hours} = {sum.(:deliveries), sum.(:interactive), sum.(:hours)}

      %{
        until: hd(week).day,
        leverage: if(hours > 0, do: interactive / hours),
        cost: if(deliveries > 0, do: sum.(:spend) / deliveries),
        slip: if(deliveries > 0, do: sum.(:escaped) / deliveries),
        few_leverage: few.(interactive) or few.(hours),
        few: few.(deliveries)
      }
    end)
  end

  defp markdown(assigns) do
    review = %{
      window: assigns.review.window,
      answer: assigns.overall.text,
      signals: signals(assigns),
      findings: Enum.take(assigns.findings, @focus),
      metrics: metrics(assigns)
    }

    Review.markdown(review, title(assigns))
  end

  defp signals(assigns), do: assigns.review.signals ++ assigns.alerts

  defp metrics(%{view: :month, months: months}), do: months
  defp metrics(%{review: review}), do: review

  defp title(%{view: view, range: range, access: access}) do
    teams = if access.chosen_teams, do: Enum.join(access.chosen_teams, ", "), else: "all teams"

    case view do
      :month -> "Monthly review: #{teams}"
      :period when range.key == "7d" -> "Weekly review: #{teams}"
      :period -> "Review: #{teams}"
    end
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    assigns =
      assign(assigns,
        signals: signals(assigns),
        metrics: metrics(assigns),
        focus:
          if(assigns.all_findings?,
            do: assigns.findings,
            else: Enum.take(assigns.findings, @focus)
          )
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Home">
        Are the agents paying off?
        <:actions>
          <Table.copy id="home-copy" text="home-markdown" />
        </:actions>
      </.page_header>

      <.card :if={@no_data?} id="connect-first" title="No agent data yet">
        <p class="text-sm">
          Connect an agent to see its first session here. It takes one command.
          <.link navigate={~p"/setup"} class="font-medium underline">Open the setup page</.link>
        </p>
      </.card>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <pre id="home-markdown" class="hidden">{@markdown}</pre>

      <section id="answers" class="space-y-3">
        <p
          id="overall"
          data-tone={@overall.tone}
          class="flex max-w-4xl gap-3 text-lg font-medium leading-snug text-balance"
        >
          <span class={["mt-2 size-2.5 shrink-0 rounded-full", tone_color(@overall.tone)]} />
          <span>{@overall.text}</span>
        </p>
        <div class="grid gap-3 lg:grid-cols-3">
          <.score
            id="ratio"
            label="Leverage"
            answer={@review.answers.ratio}
            cell={hd(@review.columns).cells.leverage}
            href={@links.ratio}
            link="Open the merged pull requests"
          />
          <.score
            id="friction"
            label="Cost"
            answer={@review.answers.friction}
            cell={hd(@review.columns).cells.cost_per_change}
            href={@links.friction}
            link="Open the sessions"
          />
          <.score
            id="slip"
            label="Slip"
            answer={@review.answers.slip}
            cell={hd(@review.columns).cells.escape_rate}
            href={@links.slip}
            link="Open the escaped pull requests"
          />
        </div>
        <div
          id="freshness"
          class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground"
        >
          <span>{@review.window}</span>
          <GearedWeb.Freshness.events_line
            :if={@range.data_until}
            id="home-data-until"
            data={@range.data_until}
          />
          <GearedWeb.Freshness.pull_requests_line id="answers-synced" data={@synced} />
        </div>
      </section>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="signals" title="Signals: what moved">
          <ul :if={@signals != []} class="divide-y divide-border">
            <li
              :for={s <- @signals}
              id={"signal-#{s.id}"}
              class="flex items-start gap-3 py-2.5 text-sm"
            >
              <.icon
                name={signal_icon(s.tone)}
                class={["mt-0.5 size-4 shrink-0", signal_color(s.tone)]}
              />
              <span class="min-w-0 flex-1">{s.text}</span>
              <.link
                navigate={s.href}
                class="shrink-0 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground hover:text-accent-ink"
              >
                See data
              </.link>
            </li>
          </ul>
          <.empty :if={@signals == []}>No signal passed its gate in this window.</.empty>
          <p class="mt-3 text-xs text-muted-foreground">
            A signal is a verdict, so it waits for evidence: a change of the three numbers that is not within noise, a tool that fails much more often than before, an agent that stops sending, a day of spend far above normal, or a forecast over the budget. The alerts to Slack use the same rules.
          </p>
        </.card>

        <Leverage.trim findings={@focus} title="Focus: what to change">
          <.link
            :if={length(@findings) > @focus}
            id="all-findings"
            patch={Table.with_query(@range, findings: if(!@all_findings?, do: "all"))}
            class="mt-2 inline-block text-sm font-medium text-accent-ink hover:underline"
          >
            {if @all_findings?,
              do: "Show the top #{@focus}",
              else: "See all #{length(@findings)} findings"}
          </.link>
        </Leverage.trim>
      </div>

      <.card id="leverage" title="Leverage by person">
        <div class="mx-auto max-w-3xl">
          <PeopleViz.person_map id="leverage-map" people={PeopleSections.map_points(@people)} />
        </div>
        <p class="mt-2 text-xs text-muted-foreground">
          Each dot is one person in this period: human hours across, deliveries of interactive sessions up. The rays are Leverage: a dot on a steeper ray gets more changes from each hour. The color is the escape rate of the person, so the map also shows Slip.
          <span :if={@access.visible != :all}>
            You see only your own dot. Admins and leads see every person.
          </span>
          <.link
            :if={@access.visible == :all}
            navigate={Filters.path(@range, @access, "/people")}
            class="font-medium text-accent-ink hover:underline"
          >
            Open the people table
          </.link>
        </p>
      </.card>

      <.card id="weeks" title="Week by week">
        <div :if={@weeks != []} class="grid gap-6 lg:grid-cols-3">
          <div :for={{key, name, metric} <- weekly()} id={"weeks-#{key}"}>
            <h3 class="text-sm font-medium">{name}</h3>
            <p class="text-xs text-muted-foreground">{Metrics.short(metric)}</p>
            <PeopleViz.trend_line
              id={"weeks-#{key}-chart"}
              label={"#{name} week by week"}
              points={
                for w <- @weeks,
                    do: {w.until, w[key], if(key == :leverage, do: w.few_leverage, else: w.few)}
              }
              format={&Metrics.format(metric, &1)}
            />
          </div>
        </div>
        <.empty :if={@weeks == []}>
          The chart needs at least one whole week. Select a longer range.
        </.empty>
        <p class="mt-2 text-xs text-muted-foreground">
          Each point is one week of this period, and of the period before it when the data covers it: the same data as the change of each number. A hollow point has fewer than {Metrics.low_confidence_events()} deliveries, or {Metrics.low_confidence_events()} human hours for Leverage, so it is low confidence.
        </p>
      </.card>

      <.card :if={@teams?} id="by-team" title="By team">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Team</.th>
                <.metric_th
                  :for={
                    metric <-
                      ~w(deliveries human_hours interactive_deliveries leverage spend cost_per_change)a
                  }
                  metric={metric}
                />
                <.th numeric>Survival</.th>
                <.th numeric>Follow-up commits</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={t <- @team_rows}
                id={"by-team-#{t.team || "none"}"}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4 text-sm">
                  <.link
                    :if={t.team}
                    navigate={Filters.path(@range, @access, "/sessions", team: t.team)}
                    class="hover:text-accent-ink"
                  >
                    {t.team}
                  </.link>
                  <span :if={!t.team}>Unassigned</span>
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:deliveries, t.deliveries)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:human_hours, if(t.human_hours > 0, do: t.human_hours))}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:interactive_deliveries, t.deliveries - t.autonomous_deliveries)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:leverage, t.ratio)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:spend, if(t.spend > 0 or is_nil(t.team), do: t.spend))}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:cost_per_change, t.spend_per_delivery)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {pct(t.survival)}
                </td>
                <td class="py-2.5 text-right tabular-nums">{pct(t.rework)}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <CostViz.coverage id="team-coverage" noun="Teams" coverage={@teams.coverage} />
        <p class="mt-3 text-xs text-muted-foreground">
          A delivery is an agent pull request merged in the period, or an agent commit that reached the default branch in the period without a pull request. Delivered counts the deliveries of all sessions. Leverage counts only the interactive deliveries, because an autonomous session has no human hours. The token cost per delivered change divides all agent spend at API list price by the deliveries, so work that did not ship counts too. Unassigned is the work of sessions without a team.
        </p>
      </.card>

      <.card id="review-metrics" title="All metrics">
        <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
          <p id="metrics-window" class="text-sm text-muted-foreground">{@metrics.window}</p>
          <.pill_group>
            <.pill
              id="view-period"
              active={@view == :period}
              patch={Table.with_query(@range, view: nil)}
            >
              Period
            </.pill>
            <.pill
              id="view-month"
              active={@view == :month}
              patch={Table.with_query(@range, view: "month")}
            >
              3 months
            </.pill>
          </.pill_group>
        </div>
        <div class="overflow-x-auto">
          <table id="review-table" class="w-full text-sm">
            <thead>
              <tr>
                <.th>Metric</.th>
                <.th :for={c <- @metrics.columns} numeric>{c.label}</.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={m <- Review.metrics()}
                id={"review-row-#{m}"}
                class="border-t border-border align-top"
              >
                <td class="min-w-36 py-2.5 pr-4 sm:min-w-44">
                  <span class="block font-medium">{Metrics.name(m)}</span>
                  <span class="block text-xs text-muted-foreground">{Metrics.get(m).base}</span>
                </td>
                <td
                  :for={c <- @metrics.columns}
                  id={"review-#{c.id}-#{m}"}
                  class="min-w-28 py-2.5 pr-4 text-right last:pr-0 sm:min-w-36"
                >
                  <.cell cell={c.cells[m]} />
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          The period view compares the window with the window of the same length before it. The 3 months view shows the calendar month of the end of the window and the 2 months before. Every change is within noise when either window has fewer than {Metrics.low_confidence_events()} events of its base. A rate changes in percentage points, other values in percent. Select a value to see the rows behind it.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp weekly do
    [
      {:leverage, "Leverage", :leverage},
      {:cost, "Cost", :cost_per_change},
      {:slip, "Slip", :escape_rate}
    ]
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :answer, :map, required: true, doc: "an answer of `GearedWeb.Answers.answers/3`"
  attr :cell, :map, required: true, doc: "the cell of the metric in `GearedWeb.Review.period/5`"
  attr :href, :string, default: nil, doc: "the list behind the answer"
  attr :link, :string, required: true

  # One of the three numbers: the value and its change, the base counts, the
  # metric with its base and the low confidence label, then the sentence.
  defp score(assigns) do
    ~H"""
    <div id={@id} class="flex min-w-0 flex-col rounded-2xl border border-border bg-card p-5">
      <div class="text-[11px] font-semibold uppercase tracking-[0.1em] text-accent-ink">{@label}</div>
      <div class="mt-3 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span class="text-4xl font-bold leading-none tracking-tight sm:text-5xl">
          {@answer.value}
        </span>
        <.change :if={@answer.change} id={"#{@id}-change"} change={@answer.change} />
      </div>
      <p :if={@cell.detail} id={"#{@id}-base"} class="mt-2 text-sm tabular-nums">
        {@cell.detail}
        <.low_confidence
          :if={@answer.low_confidence}
          id={"#{@id}-low-confidence"}
          n={elem(@answer.low_confidence, 0)}
          unit={elem(@answer.low_confidence, 1)}
          class="ml-1"
        />
      </p>
      <p id={"#{@id}-metric"} class="mt-1 text-xs text-muted-foreground">
        {Metrics.label(@answer.metric)}
      </p>
      <p :if={@answer[:size]} id={"#{@id}-size"} class="mt-2 text-xs">
        <span class="text-muted-foreground">{Metrics.name(:median_size)}:</span>
        <span class="font-semibold tabular-nums">{@answer.size.value}</span>
        <.change :if={@answer.size.change} change={@answer.size.change} class="ml-1" />
      </p>
      <p
        :if={@answer[:size] && @answer.size.warning}
        id={"#{@id}-size-warning"}
        class="mt-2 flex gap-2 text-xs text-warning"
      >
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />{@answer.size.warning}
      </p>
      <p :if={@answer[:caveat]} class="mt-2 flex gap-2 text-xs text-warning">
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />{@answer.caveat}
      </p>
      <p class="mt-3 text-xs text-muted-foreground">{@answer.sentence}</p>
      <.link
        :if={@href}
        id={"#{@id}-link"}
        navigate={@href}
        class="mt-auto pt-3 text-sm font-medium text-accent-ink hover:underline"
      >
        {@link} <.icon name="hero-arrow-right-micro" class="size-4" />
      </.link>
    </div>
    """
  end

  attr :cell, :map, required: true

  defp cell(assigns) do
    ~H"""
    <div class="flex flex-col items-end gap-1">
      <.link
        navigate={@cell.href}
        class="font-semibold tabular-nums underline decoration-border underline-offset-4 hover:text-accent-ink hover:decoration-accent-ink"
      >
        {@cell.value}
      </.link>
      <span :if={@cell.detail} class="text-xs tabular-nums text-muted-foreground">
        {@cell.detail}
      </span>
      <.change :if={@cell.change} change={@cell.change} />
      <.low_confidence
        :if={@cell.low_confidence}
        n={elem(@cell.low_confidence, 0)}
        unit={elem(@cell.low_confidence, 1)}
      />
    </div>
    """
  end

  attr :metric, :atom, required: true

  # A column header with the name of the metric and its base.
  defp metric_th(assigns) do
    ~H"""
    <.th numeric>
      <span id={"by-team-head-#{@metric}"} title={Metrics.label(@metric)}>
        {Metrics.name(@metric)}
        <span class="block text-[10px] font-normal normal-case tracking-normal">
          {Metrics.short(@metric)}
        </span>
      </span>
    </.th>
    """
  end

  # The Unassigned row when all spend has a team.
  defp unassigned(teams) do
    %{
      team: nil,
      deliveries: 0,
      autonomous_deliveries: 0,
      human_hours: 0.0,
      ratio: nil,
      spend: teams.unassigned,
      spend_per_delivery: nil,
      survival: nil,
      rework: nil
    }
  end

  defp pct(nil), do: "–"
  defp pct(share), do: "#{round(share * 100)}%"

  defp tone_color(:better), do: "bg-success"
  defp tone_color(:worse), do: "bg-destructive"
  defp tone_color(:mixed), do: "bg-warning"
  defp tone_color(_tone), do: "bg-muted-foreground/50"

  defp signal_icon(:better), do: "hero-arrow-trending-up-micro"
  defp signal_icon(_tone), do: "hero-exclamation-triangle-micro"

  defp signal_color(:better), do: "text-success"
  defp signal_color(_tone), do: "text-destructive"
end
