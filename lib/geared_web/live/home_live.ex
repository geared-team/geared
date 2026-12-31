defmodule GearedWeb.HomeLive do
  @moduledoc """
  Home shows the four totals, weekly trends, signals, findings and team rows.

  "Copy as text" copies the answer, the signals, the focus and the
  metrics of the registry for the window (`GearedWeb.Review.markdown/2`).

  The page loads again after an ingest, but the alert signals load only
  with the params, because the silent source rule reads the raw events.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Allocation, CostFlow, Timing, Trim}
  alias GearedWeb.{Answers, CostViz, Leverage, Metrics, PeopleViz, Review, Table}

  @community not Application.compile_env(:geared, :cloud)
  @weekly ~w(deliveries spend human_hours)a
  @totals [
    {:deliveries, [:lines_merged, :leverage], :ratio, "Merged PRs"},
    {:spend, [:cost_per_change], :friction, "View sessions"},
    {:human_hours, [], nil, "View activity"},
    {:agent_time, [], nil, "View sessions"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())

    star? =
      @community and not socket.assigns.current_scope.demo? and
        System.get_env("GEARED_PUBLIC_RELEASE") == "true"

    {:ok, assign(socket, :star?, star?)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      assign(socket,
        all_findings?: params["findings"] == "all",
        all_signals?: params["signals"] == "all"
      )

    authorize(socket, params, :team, &load(&1, true))
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket, false)}

  @impl true
  def handle_async(:band, {:ok, band}, socket), do: {:noreply, assign(socket, band: band)}
  def handle_async(:band, {:exit, _}, socket), do: {:noreply, socket}

  # `full?` also loads the alert signals. A page without
  # its data gets no ingest (`GearedWeb.DateRange`), so a reload always
  # follows a full load.
  defp load(socket, full?) do
    %{range: range, access: access} = socket.assigns
    now = DateTime.utc_now()
    filters = DateRange.filters(range, access, now: now)
    range_query = DateRange.query(range)

    once =
      if full?,
        do: %{
          alerts: fn ->
            asked = DateRange.asked_until(range, now)
            Review.alert_signals(filters, range_query, socket.assigns.teams?, asked)
          end
        },
        else: %{}

    first =
      Analytics.concurrently(
        Map.merge(once, %{
          outcomes: fn -> CostFlow.outcomes(filters) end,
          period: fn -> Analytics.period(filters) end,
          extras: fn -> Review.extras(filters) end,
          synced: fn -> GearedWeb.Freshness.pull_requests() end,
          no_data?: fn -> is_nil(Analytics.first_time()) end,
          me_seen?: fn -> me_seen?(socket.assigns.current_scope) end
        })
      )

    period = first.period

    # The findings reuse the tool calls of the metrics.
    waste = first.outcomes |> Map.delete("total") |> Map.values() |> CostFlow.summary()
    findings = Trim.findings(filters, period.overview, "people", first.extras.now.tools, waste)

    review = Review.period(filters, range_query, DateRange.label(range), period, first.extras)
    overview = period.overview
    teams = Allocation.split(overview.teams, overview.total.spend, & &1.team, & &1.spend)

    socket
    |> assign(Map.take(first, [:alerts]))
    |> assign(
      no_data?: first.no_data?,
      connect_me?: not first.no_data? and not first.me_seen?,
      connect_github?:
        period.context.github == :no_token and overview.total.deliveries == 0 and
          match?(%{role: "admin"}, socket.assigns.current_scope.user),
      synced: if(period.context.github != :no_token, do: first.synced),
      outcomes: first.outcomes,
      review: review,
      overall: Answers.overall(overview.total, review.answers),
      findings: Enum.map(findings, &Leverage.with_range(&1, range_query)),
      weeks: weeks(overview.total.days, period.previous_days),
      teams: teams,
      team_rows:
        Enum.reject(overview.teams, fn t ->
          is_nil(t.team) and t.spend == 0 and t.human_hours == 0 and t.deliveries == 0 and
            is_nil(t.rework)
        end)
    )
    |> then(&assign(&1, markdown: markdown(&1.assigns)))
    |> assign_new(:band, fn -> nil end)
    |> cancel_async(:band)
    |> start_async(:band, Geared.Tenant.wrap(fn -> Timing.band(filters) end))
  end

  @doc """
  Human hours and changes per human hour at 15 and 30 minutes.
  Both rates use the same delivery count as the default rate.
  """
  def bands(nil, _cells), do: %{}

  def bands(band, cells) do
    hours = {band[900] / 3600, band[1800] / 3600}
    ratio = cells[:leverage].raw
    per = &if(is_number(ratio) and &1 > 0, do: ratio * band[Timing.away()] / &1)

    %{human_hours: hours, leverage: {per.(band[900]), per.(band[1800])}}
    |> Map.reject(fn {_, {first, second}} -> is_nil(first) or is_nil(second) end)
  end

  @doc """
  The weeks of the week by week chart, oldest first, from the day rows of
  the period and of the period before (`total.days` of
  `Geared.Analytics.overview/2`). The days group into weeks back from the
  newest day, and only whole weeks show. A day at the edge of both periods
  adds up. Each week has its last day and its three totals.
  """
  def weeks(days, previous_days) do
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

      %{
        until: hd(week).day,
        deliveries: sum.(:deliveries),
        spend: sum.(:spend),
        human_hours: sum.(:hours)
      }
    end)
  end

  defp markdown(assigns) do
    review = %{
      window: assigns.review.window,
      answer:
        Enum.join(
          Enum.reject(
            [
              GearedWeb.PageAnswer.no_data_since_text(assigns.range.stopped),
              assigns.overall.text
            ],
            &is_nil/1
          ),
          " "
        ),
      signals: signals(assigns),
      findings: Trim.focus(assigns.findings),
      metrics: assigns.review
    }

    Review.markdown(review, title(assigns))
  end

  defp signals(assigns), do: assigns.review.signals ++ assigns.alerts

  defp title(%{range: range, access: access}) do
    title = if range.key == "7d", do: "Weekly review", else: "Review"

    if access.chosen_teams, do: "#{title}: #{Enum.join(access.chosen_teams, ", ")}", else: title
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    assigns =
      assign(assigns,
        signals: signals(assigns),
        totals: @totals,
        cells: hd(assigns.review.columns).cells,
        bands: bands(assigns.band, hd(assigns.review.columns).cells),
        weekly: @weekly,
        top: Trim.focus(assigns.findings)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Home
        <:actions>
          <Table.copy id="home-copy" text="home-markdown" />
        </:actions>
      </.page_header>

      <.card :if={@no_data?} id="connect-first" title="No agent data yet">
        <p :if={@current_scope.role == "admin"} class="text-sm">
          Connect Claude Code or Codex from your admin console. Geared checks each connection as data arrives.
        </p>
        <div class="mt-3 flex flex-wrap items-center gap-4 text-sm">
          <.button
            :if={@current_scope.role == "admin"}
            id="home-rollout"
            href={~p"/admin/rollout#rollout"}
            variant="primary"
          >Set up your organization</.button>
          <.link navigate={~p"/setup"} class="font-medium underline">Connect this laptop</.link>
        </div>
      </.card>

      <.card :if={@connect_me?} id="connect-me" title="Connect your laptop">
        <p class="text-sm">
          Your sessions will appear alongside your team’s sessions.
          <.link navigate={~p"/setup"} class="font-medium underline">Connect this laptop</.link>
        </p>
      </.card>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <pre id="home-markdown" class="hidden">{@markdown}</pre>

      <section id="answers" class="space-y-3">
        <p
          id="answer-text"
          data-tone={@overall.tone}
          class="text-base font-medium leading-snug empty:hidden"
        >
          <GearedWeb.PageAnswer.no_data_since range={@range} />
          <%= if @connect_github? do %>
            <.link id="connect-github" navigate={~p"/settings/integrations"} class="underline">Connect GitHub</.link>
            to track merged pull requests.
          <% else %>
            {@overall.summary}
          <% end %>
        </p>
        <div class="grid grid-cols-2 gap-3 lg:grid-cols-4">
          <.total
            :for={{metric, _, answer, link} <- @totals}
            id={"total-#{metric}"}
            metric={metric}
            cell={@cells[metric]}
            answer={answer && @review.answers[answer]}
            link={link}
            priced_href={GearedWeb.Filters.path(@range, @access, "/spend") <> "#spend-priced"}
          />
        </div>
        <.how id="totals-how" summary="How are these totals calculated?">
          <div class="grid gap-4 bg-card rounded-xl p-4 sm:grid-cols-2 lg:grid-cols-4">
            <.calculation
              :for={{metric, ratios, answer, _} <- @totals}
              id={"total-#{metric}"}
              metric={metric}
              bands={@bands}
              answer={answer && @review.answers[answer]}
              lines={for m <- ratios, @cells[m].raw != nil, do: {m, @cells[m]}}
            />
          </div>
        </.how>
        <div
          id="freshness"
          class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground"
        >
          <span>{@review.window}</span>
          <span :if={@review.answers.ratio[:caveat]} class="text-warning">{@review.answers.ratio.caveat}</span>
          <GearedWeb.Freshness.pull_requests_line :if={@synced} id="answers-synced" data={@synced} />
        </div>
      </section>

      <CostViz.outcomes
        :if={@outcomes["total"].cost > 0}
        data={@outcomes}
        range={@range}
        access={@access}
      />

      <.card id="weeks" title="Week by week">
        <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
          <GearedWeb.ChartLinks.explore section={:home} range={@range} access={@access} />
          <GearedWeb.Charts.view_toggle
            :if={@weeks != []}
            id="weekly-view"
            charts={for m <- @weekly, do: "weeks-#{m}-chart"}
          />
        </div>
        <div :if={@weeks != []} class="grid gap-6 lg:grid-cols-3">
          <div :for={metric <- @weekly} class="min-w-0" id={"weeks-#{metric}"}>
            <h3 class="text-sm font-medium">{Metrics.name(metric)}</h3>

            <PeopleViz.trend_line
              id={"weeks-#{metric}-chart"}
              label={"#{Metrics.name(metric)} week by week"}
              controls={false}
              points={for w <- @weeks, do: {w.until, w[metric], false}}
              format={&Metrics.format(metric, &1)}
              axis_format={axis_format(metric)}
            />
          </div>
        </div>
        <.empty :if={@weeks == []} range={@range}>
          The chart needs at least one whole week. Select a longer range.
        </.empty>
      </.card>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="signals" title="Recent changes">
          <ul :if={@signals != []} class="divide-y divide-border">
            <li
              :for={s <- if(@all_signals?, do: @signals, else: Enum.take(@signals, 3))}
              id={"signal-#{s.id}"}
            >
              <.link
                navigate={s.href}
                class="group flex items-start gap-3 py-3 text-sm hover:text-accent-ink"
              >
                <.icon
                  name={signal_icon(s.tone)}
                  class={["mt-0.5 size-4 shrink-0", signal_color(s.tone)]}
                />
                <span class="min-w-0 flex-1">
                  {s.text}
                  <span class="block text-xs tabular-nums text-muted-foreground">{s.numbers}</span>
                </span>
                <.icon
                  name="hero-chevron-right-micro"
                  class="size-4 shrink-0 text-muted-foreground group-hover:text-accent-ink"
                />
              </.link>
            </li>
          </ul>
          <.link
            :if={length(@signals) > 3}
            id="all-signals"
            patch={Table.with_query(@range, signals: if(!@all_signals?, do: "all"))}
            class="mt-2 inline-block text-sm font-medium text-accent-ink hover:underline"
          >
            {if @all_signals?, do: "Show fewer", else: "See all #{length(@signals)} changes"}
          </.link>
          <.empty :if={@signals == []}>No changes met the alert threshold.</.empty>
        </.card>

        <Leverage.trim
          here={@range.path}
          findings={if(@all_findings?, do: @findings, else: @top)}
          compact={!@all_findings?}
          title="What to change"
        >
          <.link
            :if={@findings != []}
            id="all-findings"
            patch={Table.with_query(@range, findings: if(!@all_findings?, do: "all"))}
            class="mt-2 inline-block text-sm font-medium text-accent-ink hover:underline"
          >
            {if @all_findings?,
              do: "Show summary",
              else: "View finding details"}
          </.link>
        </Leverage.trim>
      </div>

      <.card :if={@teams?} id="by-team" title="By team">
        <div class="overflow-x-auto">
          <table id="by-team-table" phx-hook="MobileTable" class="w-full text-sm">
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
                  <Table.mobile_toggle
                    id={"team-details-#{t.team || "none"}"}
                    label={t.team || "Unassigned"}
                  />
                  <.link
                    :if={t.team}
                    navigate={Filters.path(@range, @access, "/sessions", team: t.team)}
                    class="underline decoration-input underline-offset-4 hover:text-accent-ink"
                  >
                    {t.team}
                  </.link>
                  <span :if={!t.team}>Unassigned</span>
                </td>
                <td data-summary class="py-2.5 pr-4 text-right tabular-nums">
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
                <td data-summary class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:spend, if(t.spend > 0 or is_nil(t.team), do: t.spend))}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {Metrics.format(:cost_per_change, t.spend_per_delivery)}
                </td>
                <td class="py-2.5 text-right tabular-nums">{pct(t.rework)}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <CostViz.coverage id="team-coverage" noun="Teams" coverage={@teams.coverage} />
        <.how id="by-team-how">
          <p>
            A delivery is a merged PR that an agent opened or contributed a commit to. Direct pushes do not count.
          </p>
          <p>
            Deliveries include autonomous work. Changes per human hour counts only interactive work.
          </p>
          <p>Token cost includes unmerged work. Unassigned sessions have no team.</p>
        </.how>
      </.card>

      <aside
        :if={@star? and not @no_data? and @cells.sessions.raw > 0}
        id="home-github-star"
        phx-hook=".StarRequest"
        phx-update="ignore"
        data-user={if(@current_scope.user, do: @current_scope.user.id, else: "local")}
        hidden
        class="text-sm text-muted-foreground"
      >
        <div class="flex flex-wrap items-center gap-3">
          <a
            href="https://github.com/geared-team/geared"
            rel="noreferrer"
            class="inline-flex items-center gap-1.5 hover:text-foreground hover:underline"
          >
            <.icon name="hero-star" class="size-4" /> Star Geared on GitHub
          </a>
          <button
            id="dismiss-star"
            type="button"
            class="rounded-md px-2 py-1 text-xs hover:bg-muted"
          >
            Dismiss
          </button>
        </div>
      </aside>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".StarRequest">
        export default {
          mounted() {
            const key = `geared:star:${this.el.dataset.user}`
            try { if (localStorage.getItem(key)) return } catch {}
            this.el.hidden = false
            this.el.querySelector("button").onclick = () => {
              this.el.hidden = true
              try { localStorage.setItem(key, "1") } catch {}
            }
          }
        }
      </script>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :metric, :atom, required: true, doc: "the total, a metric of `GearedWeb.Metrics`"
  attr :cell, :map, required: true
  attr :answer, :map, default: nil
  attr :link, :string, required: true
  attr :priced_href, :string, required: true

  defp total(assigns) do
    ~H"""
    <div id={@id} data-metric={@metric} class="metric-summary flex min-w-0 flex-col">
      <div class="text-sm font-semibold text-muted-foreground">
        {Metrics.name(@metric)}
      </div>
      <div class="mt-3 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span id={"#{@id}-value"} class="text-2xl font-semibold leading-none tabular-nums sm:text-3xl">
          {if is_nil(@cell.raw), do: "No data", else: Review.big(@metric, @cell)}
        </span>
        <.change :if={@cell.change} id={"#{@id}-change"} change={@cell.change} />
      </div>
      <p :if={@cell[:at_least?]} id={"#{@id}-at-least"} class="mt-2 text-xs text-muted-foreground">
        Some requests have no price, so the token cost is at least this.
        <.link navigate={@priced_href} class="underline hover:text-foreground">
          What has no price
        </.link>
      </p>
      <p
        :if={@answer && @answer[:size] && @answer.size.warning}
        id={"#{@id}-size-warning"}
        class="mt-2 flex gap-2 text-xs text-warning"
      >
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />{@answer.size.warning}
      </p>
      <p
        :if={@answer && @answer[:warning]}
        id={"#{@id}-warning"}
        class="mt-2 flex gap-2 text-xs text-warning"
      >
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />{@answer.warning}
      </p>
      <.link
        id={"#{@id}-link"}
        navigate={@cell.href}
        class="mt-auto pt-3 text-xs sm:text-sm font-medium text-accent-ink hover:underline"
      >
        {@link} <.icon name="hero-arrow-right-micro" class="size-4" />
      </.link>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :metric, :atom, required: true
  attr :lines, :list, required: true
  attr :answer, :map, default: nil
  attr :bands, :map, required: true

  defp calculation(assigns) do
    ~H"""
    <div class="min-w-0">
      <p id={"#{@id}-metric"}>{Metrics.label(@metric)}</p>
      <p :if={@metric == :spend}>{Metrics.label(:cost_per_change)}.</p>
      <div :if={@bands[@metric]} class="mt-2">
        <.band id={"#{@id}-band"} metric={@metric} band={@bands[@metric]} />
      </div>
      <dl :if={@lines != []} class="mt-3 space-y-2">
        <div :for={{m, c} <- @lines} id={"#{@id}-#{m}"}>
          <dt class="text-xs text-muted-foreground" title={Metrics.label(m)}>{Metrics.name(m)}</dt>
          <dd class="flex flex-wrap items-baseline gap-x-2 gap-y-1">
            <span class="text-base font-semibold tabular-nums">{c.value}</span>
            <span :if={c.detail && m != :cost_per_change} class="text-sm tabular-nums">{c.detail}</span>
            <.change :if={c.change} id={"#{@id}-#{m}-change"} change={c.change} />
            <.band :if={@bands[m]} id={"#{@id}-#{m}-band"} metric={m} band={@bands[m]} />
            <.low_confidence
              :if={c.low_confidence}
              id={"#{@id}-#{m}-low-confidence"}
              n={elem(c.low_confidence, 0)}
              unit={elem(c.low_confidence, 1)}
            />
          </dd>
        </div>
      </dl>
      <p
        :if={@answer && @answer.value == "–" && @answer[:sentence]}
        id={"#{@id}-hint"}
        class="mt-3 border-t border-border pt-3 text-xs text-muted-foreground"
      >
        {@answer.sentence}
      </p>
      <p :if={@answer && @answer[:size]} id={"#{@id}-size"} class="mt-2 text-xs">
        <span class="text-muted-foreground">{Metrics.name(:median_size)}:</span>
        <span class="font-semibold tabular-nums">{@answer.size.value}</span>
        <.change :if={@answer.size.change} change={@answer.size.change} class="ml-1" />
      </p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :metric, :atom, required: true
  attr :band, :any, required: true

  defp band(assigns) do
    ~H"""
    <span
      id={@id}
      class="block w-full text-xs tabular-nums text-muted-foreground"
      title="The default limit for human time is 5 minutes."
    >
      {Metrics.format(@metric, elem(@band, 0))} at 15 minutes and {Metrics.format(
        @metric,
        elem(@band, 1)
      )} at 30 minutes
    </span>
    """
  end

  # Money on an axis has whole dollars, so the ticks fit.
  defp axis_format(metric) do
    if Metrics.get(metric).unit == "USD",
      do: &GearedWeb.Format.usd_short/1,
      else: &Metrics.format(metric, &1)
  end

  attr :metric, :atom, required: true

  # A column header with the name of the metric and its base.
  defp metric_th(assigns) do
    ~H"""
    <.th numeric>
      <span
        data-column-label={Metrics.name(@metric)}
        id={"by-team-head-#{@metric}"}
        title={Metrics.label(@metric)}
      >
        {Metrics.name(@metric)}
      </span>
    </.th>
    """
  end

  defp pct(nil), do: "–"
  defp pct(share), do: "#{round(share * 100)}%"

  defp signal_icon(:better), do: "hero-arrow-trending-up-micro"
  defp signal_icon(_tone), do: "hero-exclamation-triangle-micro"

  defp signal_color(:better), do: "text-success"
  defp signal_color(_tone), do: "text-destructive"

  # A server without people has no person to connect.
  defp me_seen?(%{user: %{email: email}}), do: Activity.person_seen?(email)
  defp me_seen?(_scope), do: true
end
