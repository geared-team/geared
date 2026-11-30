defmodule GearedWeb.DashboardLive do
  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Allocation, Health}
  alias GearedWeb.{Charts, CostViz, Leverage, Metrics}

  @token_types [
    {"input_tokens", "Input", "var(--tok-1)"},
    {"output_tokens", "Output", "var(--tok-2)"},
    {"cache_read_tokens", "Cache read", "var(--tok-3)"},
    {"cache_creation_tokens", "Cache creation", "var(--tok-4)"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, token_types: @token_types)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(
      socket,
      params,
      :team,
      &(&1
        |> assign(agent: blank(params["agent"]))
        |> load())
    )
  end

  @impl true
  def handle_info({:ingested, _signal}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    now = DateTime.utc_now()
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access, now: now)
    %{since: since, until: until} = filters
    days = DateRange.days(socket.assigns.range, now: now)
    range_query = DateRange.query(socket.assigns.range)

    bucket =
      cond do
        days <= 2 -> "hour"
        days <= 92 -> "day"
        true -> "week"
      end

    # A comparison needs data for the whole previous window of the same
    # length. Without it, the change would compare against a partial window
    # and look too large. All time never has one.
    previous_since = DateTime.add(since, -DateTime.diff(until, since))
    first = Analytics.first_time()

    previous =
      if first && DateTime.compare(first, previous_since) != :gt,
        do: Analytics.headline(%{filters | since: previous_since, until: since})

    s = Analytics.summary(filters)
    series = Analytics.series(filters, bucket)
    agents = Analytics.agents()

    assign(socket,
      agents: agents,
      s: s,
      previous: previous,
      bucket: bucket,
      buckets: series.buckets,
      markers: Geared.Annotations.markers(filters, bucket),
      agent_series: Enum.map(agents, &{&1, agent_label(&1), agent_color(&1)}),
      sessions_by: values(series.rows, :sessions),
      tokens_by: values(series.rows, :tokens),
      cost_by: values(series.rows, :cost),
      by_team: Allocation.split(s.cost_by_team, s.headline.cost, &elem(&1, 0), &elem(&1, 1)),
      by_model: Allocation.split(s.models, s.headline.cost, & &1.model, & &1.cost),
      priced: Analytics.priced(filters),
      token_total: s.tokens |> Map.values() |> Enum.sum(),
      synced: GearedWeb.Freshness.pull_requests(),
      tool_calls: Enum.sum_by(s.tool_results, & &1.calls),
      tool_failures: Enum.sum_by(s.tool_results, & &1.failures),
      unpriced: Enum.any?(s.models, &(is_nil(&1.cost) and &1.tokens > 0)),
      empty?: agents == []
    )
    # These two cards load after the others, so the page is not slower.
    |> assign_async(:burn, fn -> {:ok, %{burn: Analytics.Burn.burn(filters, now)}} end)
    |> assign_async(:budgets, fn -> {:ok, %{budgets: budgets(filters, now)}} end)
    # Cursor sends cost only through OpenTelemetry, on the Enterprise plan.
    |> assign_async(:cursor_gap, fn ->
      cursor? = "cursor" in agents and filters[:agent] in [nil, "cursor"]

      {:ok, %{cursor_gap: if(cursor?, do: Health.gap(Map.put(filters, :agent, "cursor"), :otel))}}
    end)
    # The cost waterfall and the money flow moved here from the home page.
    |> assign_async(:money, fn ->
      {:ok, %{money: Leverage.money_data(filters, range_query)}}
    end)
    |> assign_async(:calendar, fn ->
      {:ok, %{calendar: Analytics.ActivityCalendar.calendar(filters)}}
    end)
  end

  defp values(rows, key), do: Map.new(rows, &{{&1.bucket, &1.agent}, &1[key] || 0})

  # The label links to the sessions with a failed call, so it names them
  # and their count. The value counts calls.

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Usage">
        Agent activity
        <:subtitle>
          Sessions, tokens, cost and output from Claude Code and Codex, grouped by model and agent.
        </:subtitle>
      </.page_header>

      <div
        :if={@empty?}
        id="empty"
        class="rounded-2xl border border-dashed border-border bg-card p-10 text-center"
      >
        <h2 class="font-display text-2xl font-semibold tracking-[-0.03em]">
          No agent data yet
        </h2>
        <p class="mt-2 text-sm text-muted-foreground">
          Point Claude Code or Codex at this server, or import local history. Data shows here after the first export.
        </p>
        <.button navigate={~p"/setup"} variant="primary" class="mt-5">Connect an agent</.button>
      </div>

      <div :if={length(@agents) > 1} id="agent-filter" class="flex flex-wrap items-center gap-2">
        <.pill_group>
          <.pill
            :for={agent <- [nil | @agents]}
            id={"agent-#{agent || "all"}"}
            active={agent == @agent}
            patch={GearedWeb.Table.with_query(@range, agent: agent)}
          >
            {if agent, do: agent_label(agent), else: "All agents"}
          </.pill>
        </.pill_group>
      </div>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <section id="headline" class="grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <.stat
          id="stat-sessions"
          label={Metrics.name(:sessions)}
          value={Metrics.format(:sessions, @s.headline.sessions)}
          change={change(@s.headline, @previous, :sessions)}
          href={Filters.path(@range, @access, "/sessions")}
        />
        <.stat
          id="stat-cost"
          label={Metrics.name(:spend)}
          value={Metrics.format(:spend, @s.headline.cost)}
          change={change(@s.headline, @previous, :spend)}
          hint={cost_hint(@s.headline)}
        />
        <.stat
          id="stat-ratio"
          label={"#{Metrics.name(:agent_time)} per keyboard hour"}
          value={ratio(@s.headline.agent_seconds, @s.headline.human_seconds)}
          hint={"#{Metrics.format(:agent_time, @s.headline.agent_seconds)} agent, #{duration(@s.headline.human_seconds)} keyboard"}
        />
        <.stat
          id="stat-output"
          label={"#{Metrics.name(:commits)} / #{Metrics.name(:pull_requests)}"}
          value={"#{int(@s.headline.commits)} / #{Metrics.format(:pull_requests, @s.headline.pull_requests)}"}
          change={change(@s.headline, @previous, :commits)}
          hint={
            @s.headline.lines_added &&
              "+#{int(@s.headline.lines_added)} / -#{int(@s.headline.lines_removed)} lines"
          }
          synced={@s.headline.lines_added && @synced}
        />
      </section>
      <CostViz.priced id="spend-priced" priced={@priced} class="-mt-3" />

      <section id="trends" class="grid gap-3 lg:grid-cols-3">
        <.card id="trend-sessions" title="Sessions">
          <Charts.stacked_columns
            id="chart-sessions"
            buckets={@buckets}
            series={@agent_series}
            values={@sessions_by}
            format={&int/1}
            integer
            bucket_label={&bucket_label(&1, @bucket)}
            markers={@markers}
          />
        </.card>
        <.card id="trend-tokens" title="Tokens">
          <Charts.stacked_columns
            id="chart-tokens"
            buckets={@buckets}
            series={@agent_series}
            values={@tokens_by}
            format={&compact/1}
            bucket_label={&bucket_label(&1, @bucket)}
            markers={@markers}
          />
        </.card>
        <.card id="trend-cost" title="Cost, USD">
          <Charts.stacked_columns
            id="chart-cost"
            buckets={@buckets}
            series={@agent_series}
            values={@cost_by}
            format={&usd_short/1}
            bucket_label={&bucket_label(&1, @bucket)}
            markers={@markers}
          />
          <p :if={@unpriced} class="mt-3 text-xs text-muted-foreground">
            Codex sends no cost. Geared estimates it from tokens and list prices, and models without a price stay out.
          </p>
          <GearedWeb.HealthLive.gap
            id="cursor-cost-gap"
            signal={:otel}
            label="Cursor cost (OpenTelemetry)"
            gap={@cursor_gap.result}
          />
        </.card>
      </section>

      <p :if={@markers != []} id="markers-note" class="-mt-3 text-xs text-muted-foreground">
        Vertical lines mark changes. Open
        <.link navigate={~p"/changes"} class="underline hover:text-foreground">Changes</.link>
        to compare the numbers before and after each one.
      </p>

      <.card id="burn-up" title="Budget this month">
        <.async_result :let={burn} assign={@burn}>
          <:loading><.loading_card /></:loading>
          <.burn_up burn={burn} agent={@agent} />
        </.async_result>
      </.card>

      <.card id="budget-months" title="Budget and actual by month">
        <.async_result :let={budgets} assign={@budgets}>
          <:loading><.loading_card /></:loading>
          <.budget_months budgets={budgets} />
        </.async_result>
      </.card>

      <.async_result :let={money} assign={@money}>
        <:loading>
          <.card id="money-loading" title="From spend to lasting code"><.loading_card /></.card>
        </:loading>
        <Leverage.money cost={money.cost} priced={money.priced} synced={@synced} teams?={@teams?} />
      </.async_result>

      <.card id="activity-calendar" title="When agents and people work">
        <.async_result :let={calendar} assign={@calendar}>
          <:loading><.loading_card /></:loading>
          <CostViz.calendar id="calendar" calendar={calendar} />
        </.async_result>
        <p class="mt-2 text-xs text-muted-foreground">
          Hours of the range in the {Analytics.timezone()} time zone, with human steering as the waits before prompts.
        </p>
      </.card>

      <div class="grid gap-3 md:grid-cols-2 xl:grid-cols-3">
        <.card id="tokens" title="Tokens by type">
          <div class="mb-4 flex h-3 gap-0.5 overflow-hidden rounded-sm">
            <div
              :for={{type, _, color} <- @token_types}
              style={"width: #{share(@s.tokens[type], @token_total)}%; background: #{color}"}
            />
          </div>
          <.rows rows={
            for {type, label, color} <- @token_types do
              {label, compact(@s.tokens[type]), share_label(@s.tokens[type], @token_total), color}
            end
          } />
        </.card>

        <.card id="models" title="Models">
          <.rows rows={
            for m <- @by_model.rows do
              {"#{m.model} · #{agent_label(m.agent)}", usd(m.cost), compact(m.tokens), nil,
               Filters.path(@range, @access, "/sessions", model: m.model, agent: m.agent)}
            end ++ [unassigned(@by_model, "–")]
          } />
          <CostViz.coverage id="model-coverage" noun="Models" coverage={@by_model.coverage} />
        </.card>

        <.card :if={@teams?} id="cost-by-team" title="Cost by team">
          <.rows rows={
            for {team, cost} <- @by_team.rows do
              {team, usd(cost), share_label(cost, @s.headline.cost), nil,
               Filters.path(@range, @access, "/sessions", team: team)}
            end ++ [unassigned(@by_team, share_label(@by_team.unassigned, @s.headline.cost))]
          } />
          <CostViz.coverage id="team-coverage" noun="Teams" coverage={@by_team.coverage} />
        </.card>

        <.card id="tool-errors" title="Tool errors">
          <p class="mb-3 text-sm text-muted-foreground">
            {int(@tool_failures)} failed of {int(@tool_calls)} tool calls ({share_label(
              @tool_failures,
              @tool_calls
            )}). {int(@s.api_errors)} API errors.
          </p>
          <.rows rows={
            for t <- Enum.take(Enum.filter(@s.tool_results, &(&1.failures > 0)), 8) do
              {t.tool || "unknown tool", "#{t.failures} / #{t.calls}",
               share_label(t.failures, t.calls), nil,
               t.tool && Filters.path(@range, @access, "/tool-failures", tool: t.tool)}
            end
          } />
          <p class="mt-3 text-xs text-muted-foreground">
            A tool opens its sessions with a failed call. The numbers count calls.
          </p>
        </.card>

        <.card id="decisions" title="Edit decisions">
          <.rows rows={[
            {"Accepted", int(@s.measures["edits_accepted"]), nil, nil},
            {"Rejected", int(@s.measures["edits_rejected"]), nil, nil},
            {"Accept rate",
             share_label(
               @s.measures["edits_accepted"],
               (@s.measures["edits_accepted"] || 0) + (@s.measures["edits_rejected"] || 0)
             ), nil, nil}
          ]} />
          <p class="mt-3 text-xs text-muted-foreground">
            A signal of tool quality, not of productivity. Claude Code telemetry only, not imported transcripts.
          </p>
        </.card>

        <.card id="active-time" title="Active time">
          <.rows rows={[
            {"Keyboard", duration(@s.measures["human_seconds"]), nil, nil},
            {"Agent", duration(@s.measures["agent_seconds"]), nil, nil}
          ]} />
          <p class="mt-3 text-xs text-muted-foreground">
            Claude Code reports both. Keyboard time is the time a person types, not the human hours of Leverage. Codex reports agent turn time only. Imported transcripts have neither.
          </p>
        </.card>
      </div>

      <div class="grid gap-3 lg:grid-cols-3">
        <.card
          :if={@access.visible == :all}
          id="top-sessions"
          title="Sessions with the highest cost"
          class="lg:col-span-2"
        >
          <dl class="divide-y divide-border text-sm">
            <div :for={t <- @s.top_sessions} class="flex items-center gap-2 py-2">
              <dt class="flex-1 truncate">
                <.link
                  navigate={~p"/sessions/#{t.session_id}"}
                  class="font-medium hover:text-accent-ink"
                >
                  {t.project || String.slice(t.session_id, 0, 8)}
                </.link>
                <span class="text-muted-foreground">· {agent_label(t.agent)}</span>
              </dt>
              <dd class="w-24 text-right text-xs tabular-nums text-muted-foreground">
                {t.requests} req
              </dd>
              <dd class="w-24 text-right text-xs tabular-nums">
                {usd(t.cost)}
              </dd>
            </div>
          </dl>
          <.empty :if={@s.top_sessions == []} />
        </.card>

        <.card id="permissions-link" title="Permission prompts">
          <p class="text-sm text-muted-foreground">
            See which tools people approve by hand, and which allow rules would remove those prompts.
          </p>
          <.button navigate={Filters.path(@range, @access, "/permissions")} class="mt-4">
            Open report <.icon name="hero-arrow-right-micro" class="size-4" />
          </.button>
        </.card>
      </div>

      <%!-- A member sees the org totals, not the sessions of other people. --%>
      <.card :if={@access.visible == :all} id="sessions" title="Recent sessions">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Session</.th>
                <.th>Agent</.th>
                <.th :if={@teams?}>Team</.th>
                <.th>Last seen</.th>
                <.th numeric>Cost, USD</.th>
                <.th numeric>Tokens</.th>
                <.th numeric>Lines added</.th>
                <.th numeric>Commits</.th>
                <.th numeric>Agent / human</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={row <- @s.recent_sessions}
                class="border-t border-border transition-colors hover:bg-muted"
              >
                <td class="py-2.5 pr-4">
                  <.link
                    navigate={~p"/sessions/#{row.session_id}"}
                    class="font-mono text-xs hover:text-accent-ink"
                  >
                    {String.slice(row.session_id, 0, 8)}
                  </.link>
                </td>
                <td class="py-2.5 pr-4 text-sm">
                  <span
                    class="mr-1.5 inline-block size-2 rounded-sm align-middle"
                    style={"background: #{agent_color(row.agent)}"}
                  />{agent_label(row.agent)}
                </td>
                <td :if={@teams?} class="py-2.5 pr-4 text-sm">{row.team || "–"}</td>
                <td class="py-2.5 pr-4 text-muted-foreground">{ago(row.last_seen)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{usd(row.cost)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{compact(row.tokens)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {int(row.measures["lines_added"])}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{int(row.commits)}</td>
                <td class="py-2.5 text-right tabular-nums text-muted-foreground">
                  {duration(row.measures["agent_seconds"])} / {duration(row.measures["human_seconds"])}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@s.recent_sessions == []} />
        </div>
        <p class="mt-3">
          <.button id="all-sessions" navigate={Filters.path(@range, @access, "/sessions")}>
            All sessions <.icon name="hero-arrow-right-micro" class="size-4" />
          </.button>
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp loading_card(assigns) do
    ~H"""
    <p class="py-10 text-center text-sm text-muted-foreground">Loading the data...</p>
    """
  end

  attr :burn, :map, required: true
  attr :agent, :string, required: true

  defp burn_up(assigns) do
    ~H"""
    <p id="burn-summary" class="mb-3 text-sm">
      <span class="font-semibold tabular-nums">{usd(@burn.spent)}</span>
      spent in {Calendar.strftime(@burn.today, "%B")}{budget_share(@burn)}.
      <span :if={@burn.forecast}>
        Forecast for {Calendar.strftime(@burn.last_day, "%b %-d")}:
        <span class="font-semibold tabular-nums">{usd(@burn.forecast.end)}</span>
        (80% range {usd(@burn.forecast.low)} to {usd(@burn.forecast.high)}).
      </span>
      <span :if={!@burn.budget} class="text-muted-foreground">
        No budget for this view. <.link navigate={~p"/settings"} class="underline">Set one</.link>.
      </span>
      <span :if={@agent} class="text-muted-foreground">All agents, because the budget covers all agents.</span>
    </p>
    <CostViz.burnup id="burn" burn={@burn} />
    <p :if={@burn.forecast} id="burn-basis" class="mt-2 text-sm">
      From the last {@burn.forecast.weeks} weeks: a typical week costs <span class="font-semibold tabular-nums">{usd(@burn.forecast.week)}</span>, from {usd(
        @burn.forecast.week_low
      )} to {usd(@burn.forecast.week_high)}.
    </p>
    <p :if={!@burn.forecast} id="burn-thin" class="mt-2 text-sm text-muted-foreground">
      Forecast needs {Analytics.Burn.min_weeks()} weeks of data. It has {days(@burn.history_days)}.
    </p>
    <dl
      id="burn-outlook"
      class="mt-4 grid gap-y-2 border-t border-border pt-3 text-sm"
    >
      <div :for={{key, label} <- outlook_rows(@burn.outlook)} id={"outlook-#{key}"}>
        <dt class="text-xs text-muted-foreground">{label}</dt>
        <dd :if={@burn.outlook[:weeks]} class="mt-0.5">
          <span class="font-semibold tabular-nums">{usd(@burn.outlook[key].total)}</span>
          <span class="text-muted-foreground">
            from {usd(@burn.outlook[key].low)} to {usd(@burn.outlook[key].high)}
          </span>
        </dd>
        <dd :if={@burn.outlook[:needs]} class="mt-0.5 text-muted-foreground">
          The forecast needs {more_weeks(@burn.outlook.needs)} of data.
        </dd>
      </div>
    </dl>
    <p class="mt-3 text-xs text-muted-foreground">
      Geared builds the rest of this month 1,000 times from whole weeks of the last {if @burn.forecast,
        do: @burn.forecast.weeks,
        else: 8} weeks. The dashed line is the median, and the band holds 80% of the results. Next month and next quarter use a straight line through the last {Analytics.Burn.line_min()} to 12 weekly totals. Their band comes from the spread of the weeks around the line.
      <span :if={@burn.region}>Public holidays of {@burn.region} count as holidays.</span>
      <span :if={!@burn.region}>
        Public holidays count as normal days. <.link navigate={~p"/settings"} class="underline">Set a holiday region</.link>.
      </span>
    </p>
    """
  end

  attr :budgets, :list, required: true

  defp budget_months(assigns) do
    ~H"""
    <p :if={@budgets == []} id="budget-months-none" class="text-sm text-muted-foreground">
      This view has no budget. <.link navigate={~p"/settings"} class="underline">Set one</.link>.
    </p>
    <div :for={b <- @budgets} id={"budget-months-#{b.team || "all"}"} class="mb-5 last:mb-0">
      <h3 class="mb-2 text-sm font-medium">
        {b.team || "All spend"}
        <span :if={b.kept_since} class="ml-1 text-xs font-normal text-muted-foreground">
          Budget changes kept from {Calendar.strftime(b.kept_since, "%-d %B %Y")}
        </span>
      </h3>
      <div class="overflow-x-auto">
        <table class="w-full text-sm">
          <thead>
            <tr>
              <.th>Month</.th>
              <.th numeric>Budget</.th>
              <.th numeric>Actual</.th>
              <.th numeric>Difference</.th>
              <.th numeric>Forecast</.th>
            </tr>
          </thead>
          <tbody class="text-xs">
            <tr
              :for={m <- b.months}
              id={"budget-month-#{b.team || "all"}-#{m.month}"}
              class="border-t border-border"
            >
              <td class="py-2 pr-4">{m.month}</td>
              <td class="py-2 pr-4 text-right tabular-nums">
                {if m.budget, do: usd(m.budget), else: "–"}<span
                  :if={m.budget && m.assumed}
                  class="text-muted-foreground"
                  title="Before the first budget change that Geared kept"
                >*</span>
              </td>
              <td class="py-2 pr-4 text-right tabular-nums">{usd(m.actual)}</td>
              <td class={[
                "py-2 pr-4 text-right tabular-nums",
                m.difference && m.difference > 0 && "text-destructive"
              ]}>
                {difference(m.difference)}
              </td>
              <td class="py-2 text-right tabular-nums">
                {if m[:forecast], do: usd(m.forecast.end), else: "–"}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    <p :if={@budgets != []} class="mt-3 text-xs text-muted-foreground">
      Actual is the spend of all model requests in the calendar month, at API list price, as for the budget alerts. Difference is actual minus budget. The forecast is for the end of the current month. The table starts at the first month with data. Geared keeps each budget change from the date under the team name. A month before that date uses the first budget that Geared kept, with a *.
    </p>
    """
  end

  defp difference(nil), do: "–"
  defp difference(d) when d > 0, do: "#{usd(d)} over"
  defp difference(d), do: "#{usd(-d)} under"

  # The budget months of the teams of the view, with the forecast of the
  # current month (`Analytics.Burn`) on the newest month.
  defp budgets(filters, now) do
    for b <- Geared.Notify.budget_months(filters.teams, now) do
      teams = if b.team, do: [b.team], else: :all
      forecast = Analytics.Burn.burn(%{filters | teams: teams}, now).forecast
      [current | past] = b.months
      %{b | months: [Map.put(current, :forecast, forecast) | past]}
    end
  end

  defp outlook_rows(%{month: m, quarter: q}),
    do: [
      month: "Next month, #{Calendar.strftime(m.first, "%B")}",
      quarter:
        "Next quarter, #{Calendar.strftime(q.first, "%B")} to #{Calendar.strftime(q.last, "%B %Y")}"
    ]

  defp outlook_rows(_needs), do: [month: "Next month", quarter: "Next quarter"]

  defp days(1), do: "1 day"
  defp days(n), do: "#{n} days"

  defp more_weeks(1), do: "1 more week"
  defp more_weeks(n), do: "#{n} more weeks"

  defp budget_share(%{budget: nil}), do: ""

  defp budget_share(burn),
    do: " of the #{usd(burn.budget)} budget, #{round(burn.spent / burn.budget * 100)}%"

  # The last row of an allocation card: the spend without a team or model.
  defp unassigned(allocation, extra), do: {"Unassigned", usd(allocation.unassigned), extra, nil}

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: v

  # The headline field of each metric.
  @fields %{sessions: :sessions, spend: :cost, commits: :commits}

  defp change(_current, nil, _metric), do: nil

  defp change(current, previous, metric) do
    field = @fields[metric]
    {now, before} = {Map.fetch!(current, field) || 0, Map.fetch!(previous, field) || 0}

    Metrics.change(metric, now, before,
      noise: Metrics.few?(metric, current) or Metrics.few?(metric, previous)
    )
  end

  defp cost_hint(%{estimated_cost: e, cost: c, tokens: t}) when e > 0,
    do: "#{compact(t)} tokens, #{share_label(e, c)} estimated from list prices"

  defp cost_hint(headline), do: "#{compact(headline.tokens)} tokens"

  defp bucket_label(%NaiveDateTime{} = t, "hour"), do: "#{t.hour}h"
  defp bucket_label(%NaiveDateTime{} = t, _), do: Calendar.strftime(t, "%b %-d")
end
