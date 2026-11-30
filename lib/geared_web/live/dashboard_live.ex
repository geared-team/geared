defmodule GearedWeb.DashboardLive do
  @moduledoc """
  The spend page at `/spend`: what do we spend, and do we stay in budget?
  It follows the page anatomy of `docs/vision.md`:

  1. The question, as the title.
  2. The answer: the spend with its change, and the forecast of the month
     against the budget (`GearedWeb.Answers.spend/4`). One freshness line.
  3. Breakdown: the spend by day or week as bars, by agent, and the budget
     of this month with its forecast.
  4. The findings of the area.
  5. The budget by month, the spend by person with the Unassigned row (the
     rows of the page, with pages and a CSV export), by team when the org
     uses teams, the models with the unpriced mark, the seats, the costliest
     sessions, the cost by repository or by agent (`split`, `repo` by
     default) with the Unassigned row (`Geared.Analytics.Delivery.cost_split/1`)
     and the spend by issue key of the agent pull requests. The cost split
     and the spend by issue read data older than the raw rows, as the
     delivery page does, so all time starts at 1970.

  A member sees the totals, not the spend or the names of other people.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics, Seats}
  alias Geared.Analytics.{Allocation, Health, Outcomes, Overview}
  alias GearedWeb.{Answers, Charts, CostViz, Leverage, Metrics, PageAnswer, Table}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @doc "The columns of the spend by person, on the page and in the CSV export."
  def columns do
    [
      %{key: "person", label: "Person", numeric: false, csv: & &1.person},
      %{key: "spend", label: "#{Metrics.name(:spend)} (USD)", numeric: true, csv: & &1.spend},
      %{key: nil, label: "Share of spend (%)", numeric: true, csv: &(&1.share && &1.share * 100)}
    ]
  end

  @doc """
  All rows of the spend by person for `params`, for the CSV export, with
  the Unassigned row last. A member gets no rows.
  """
  def export(range, %{visible: :all} = access, params) do
    filters = DateRange.filters(range, access)
    total = Analytics.total_spend(filters)
    split = split(filters, total)
    unassigned = %{person: "Unassigned", spend: split.unassigned, share: nil}

    {:ok, "spend-by-person", columns(),
     Table.sort(person_rows(split, total), table(params), columns()) ++ [unassigned]}
  end

  def export(_range, _access, _params), do: :error

  defp table(params), do: Table.params(params, columns(), {"person", "asc"})

  defp split(filters, total),
    do: Allocation.split(Overview.spend_by_person(filters), total, &elem(&1, 0), &elem(&1, 1))

  defp person_rows(split, total) do
    for {person, spend} <- split.rows,
        do: %{person: person, spend: spend, share: if(total > 0, do: spend / total)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(
      socket,
      params,
      :team,
      &(&1
        |> assign(
          agent: blank(params["agent"]),
          table: table(params),
          split: if(params["split"] == "agent", do: "agent", else: "repo")
        )
        |> load())
    )
  end

  @impl true
  def handle_info({:ingested, _signal}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{range: range, access: access} = socket.assigns
    now = DateTime.utc_now()
    filters = DateRange.filters(range, access, now: now)
    # The cost split and the spend by issue read data older than the raw
    # rows, as the delivery page does, so all time starts at 1970.
    pr_filters = DateRange.filters(range, access, now: now, all_since: ~U[1970-01-01 00:00:00Z])
    days = DateRange.days(range, now: now)
    range_query = DateRange.query(range)

    bucket =
      cond do
        days <= 2 -> "hour"
        days <= 92 -> "day"
        true -> "week"
      end

    previous = PageAnswer.previous(filters, &Analytics.headline/1)
    s = Analytics.summary(filters)
    series = Analytics.series(filters, bucket)
    agents = Analytics.agents()
    all? = access.visible == :all
    people = split(filters, s.headline.cost)

    {person_page, table} =
      if all?,
        do:
          people
          |> person_rows(s.headline.cost)
          |> Table.sort(socket.assigns.table, columns())
          |> Table.slice(socket.assigns.table),
        else: {[], socket.assigns.table}

    assign(socket,
      agents: agents,
      s: s,
      answer: Answers.spend(s.headline.cost, previous && previous.cost, range, filters),
      compared: previous != nil,
      bucket: bucket,
      buckets: series.buckets,
      markers: Geared.Annotations.markers(filters, bucket),
      agent_series: Enum.map(agents, &{&1, agent_label(&1), agent_color(&1)}),
      cost_by: Map.new(series.rows, &{{&1.bucket, &1.agent}, &1[:cost] || 0}),
      by_team: Allocation.split(s.cost_by_team, s.headline.cost, &elem(&1, 0), &elem(&1, 1)),
      by_model: Allocation.split(s.models, s.headline.cost, & &1.model, & &1.cost),
      people: people,
      person_rows: person_page,
      table: table,
      seats: Analytics.seats(filters, Seats.counts(), filters.until),
      priced: Analytics.priced(filters),
      unpriced: Enum.any?(s.models, &(is_nil(&1.cost) and &1.tokens > 0)),
      empty?: agents == []
    )
    # These cards load after the others, so the page is not slower.
    |> assign_async(:burn, fn -> {:ok, %{burn: Analytics.Burn.burn(filters, now)}} end)
    |> assign_async(:budgets, fn -> {:ok, %{budgets: budgets(filters, now)}} end)
    |> assign_async(:cost_split, fn ->
      {:ok, %{cost_split: Analytics.Delivery.cost_split(pr_filters)}}
    end)
    |> assign_async(:issues, fn ->
      {:ok, %{issues: Outcomes.spend_by_issue(pr_filters)}}
    end)
    |> assign_async(:findings, fn ->
      {:ok, %{findings: Leverage.area_findings(filters, ["/spend"], range_query)}}
    end)
    # Cursor sends cost only through OpenTelemetry, on the Enterprise plan.
    |> assign_async(:cursor_gap, fn ->
      cursor? = "cursor" in agents and filters[:agent] in [nil, "cursor"]

      {:ok, %{cursor_gap: if(cursor?, do: Health.gap(Map.put(filters, :agent, "cursor"), :otel))}}
    end)
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Spend">
        What do we spend, and do we stay in budget?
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

      <PageAnswer.answer range={@range} compared={@compared}>
        {@answer}
        <.async_result :let={burn} assign={@burn}>
          <span id="answer-forecast">{Answers.spend_forecast(burn)}</span>
        </.async_result>
      </PageAnswer.answer>
      <CostViz.priced id="spend-priced" priced={@priced} class="-mt-3" />

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="trend-cost" title={"Spend by #{@bucket}, USD"}>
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
          <p :if={@markers != []} id="markers-note" class="mt-3 text-xs text-muted-foreground">
            Vertical lines mark changes. Open
            <.link navigate={~p"/changes"} class="underline hover:text-foreground">Changes</.link>
            to compare the numbers before and after each one.
          </p>
          <GearedWeb.HealthLive.gap
            id="cursor-cost-gap"
            signal={:otel}
            label="Cursor cost (OpenTelemetry)"
            gap={@cursor_gap.result}
          />
        </.card>

        <.card id="burn-up" title="Budget this month">
          <.async_result :let={burn} assign={@burn}>
            <:loading><.loading_card /></:loading>
            <.burn_up burn={burn} agent={@agent} />
          </.async_result>
        </.card>
      </div>

      <.async_result :let={findings} assign={@findings}>
        <:loading>
          <.card id="trim" title="What to change">
            <p class="py-6 text-center text-sm text-muted-foreground">Loading the findings...</p>
          </.card>
        </:loading>
        <Leverage.trim findings={findings} title="What to change" />
      </.async_result>

      <.card id="budget-months" title="Budget and actual by month">
        <.async_result :let={budgets} assign={@budgets}>
          <:loading><.loading_card /></:loading>
          <.budget_months budgets={budgets} />
        </.async_result>
      </.card>

      <.card id="cost-by-person" title="Spend by person">
        <%= if @access.visible == :all do %>
          <div :if={@table.total > 0} class="mb-3">
            <Table.tools
              for="cost-by-person-table"
              export="spend-by-person"
              range={@range}
              total={@table.total}
            />
          </div>
          <div class="overflow-x-auto">
            <table id="cost-by-person-table" class="w-full text-sm">
              <thead>
                <tr>
                  <Table.header :for={c <- columns()} column={c} table={@table} range={@range} />
                </tr>
              </thead>
              <tbody class="text-xs">
                <tr
                  :for={row <- @person_rows}
                  id={"cost-by-person-#{row.person}"}
                  class="border-t border-border"
                >
                  <td class="py-2.5 pr-4 text-sm">
                    <.link
                      navigate={~p"/people/#{row.person}?#{DateRange.query(@range)}"}
                      class="hover:text-accent-ink"
                    >
                      {row.person}
                    </.link>
                  </td>
                  <td class="py-2.5 pr-4 text-right tabular-nums">{usd(row.spend)}</td>
                  <td class="py-2.5 text-right tabular-nums">
                    {share_label(row.spend, @s.headline.cost)}
                  </td>
                </tr>
                <tr id="cost-by-person-unassigned" class="border-t border-border">
                  <td class="py-2.5 pr-4 text-sm">Unassigned</td>
                  <td class="py-2.5 pr-4 text-right tabular-nums">{usd(@people.unassigned)}</td>
                  <td class="py-2.5 text-right tabular-nums">
                    {share_label(@people.unassigned, @s.headline.cost)}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <Table.pager :if={@table.total > 0} id="cost-by-person-pager" table={@table} range={@range} />
          <CostViz.coverage id="person-coverage" noun="People" coverage={@people.coverage} />
          <p class="mt-3 text-xs text-muted-foreground">
            The spend of each person at API list price. A person opens their page.
          </p>
          <.how id="cost-by-person-how">
            <p>
              The rows are in name order until you pick a column. Unassigned is the spend of sessions without a person, such as OpenCode sessions.
            </p>
          </.how>
        <% else %>
          <p id="cost-by-person-hidden" class="text-sm text-muted-foreground">
            Only admins and leads see the spend of each person. Your own spend is on <.link
              navigate={~p"/people/#{@current_scope.user.email}"}
              class="underline"
            >
              your page
            </.link>.
          </p>
        <% end %>
      </.card>

      <div class="grid gap-3 md:grid-cols-2">
        <.card id="models" title="Models">
          <.rows rows={
            for m <- @by_model.rows do
              {"#{m.model} · #{agent_label(m.agent)}", usd(m.cost), compact(m.tokens), nil,
               Filters.path(@range, @access, "/sessions", model: m.model, agent: m.agent)}
            end ++ [unassigned(@by_model, "–")]
          } />
          <CostViz.coverage id="model-coverage" noun="Models" coverage={@by_model.coverage} />
        </.card>

        <.card :if={@teams?} id="cost-by-team" title="Spend by team">
          <.rows rows={
            for {team, cost} <- @by_team.rows do
              {team, usd(cost), share_label(cost, @s.headline.cost), nil,
               Filters.path(@range, @access, "/sessions", team: team)}
            end ++ [unassigned(@by_team, share_label(@by_team.unassigned, @s.headline.cost))]
          } />
          <CostViz.coverage id="team-coverage" noun="Teams" coverage={@by_team.coverage} />
        </.card>

        <.card id="seats" title="Seats">
          <table :if={@seats != []} class="w-full text-sm">
            <thead>
              <tr>
                <.th>Agent</.th>
                <.th numeric>Paid seats</.th>
                <.th numeric>Active, 30 days</.th>
                <.th numeric>In use</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={s <- @seats} id={"seats-#{s.agent}"} class="border-t border-border">
                <td class="py-2.5 pr-4 text-sm">{agent_label(s.agent)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{s.seats}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{s.active}</td>
                <td class={["py-2.5 text-right tabular-nums", s.active < s.seats && "text-warning"]}>
                  {round(s.active / s.seats * 100)}%
                </td>
              </tr>
            </tbody>
          </table>
          <div :if={@seats != [] and @access.visible == :all} id="idle-seats" class="mt-4">
            <p class="mb-2 text-[11px] font-semibold uppercase tracking-[0.1em] text-muted-foreground">
              No session in 30 days
            </p>
            <ul class="divide-y divide-border text-sm">
              <li
                :for={{agent, i} <- for(s <- @seats, i <- s.idle, do: {s.agent, i})}
                id={"idle-#{agent}-#{i.person}"}
                class="flex items-center gap-2 py-2"
              >
                <.link
                  navigate={~p"/people/#{i.person}?#{DateRange.query(@range)}"}
                  class="flex-1 truncate hover:text-accent-ink"
                >
                  {i.person}
                </.link>
                <span class="text-muted-foreground">{agent_label(agent)}</span>
                <span class="w-24 text-right text-xs text-muted-foreground">{ago(i.last)}</span>
              </li>
            </ul>
            <.empty :if={Enum.all?(@seats, &(&1.idle == []))}>
              Everyone who used an agent in the {DateRange.trailing(@range, "90 days")} also used it in the {DateRange.trailing(
                @range,
                "30 days"
              )}.
            </.empty>
          </div>
          <.empty :if={@seats == []}>
            No paid seats yet. An admin enters them on the settings page.
          </.empty>
          <.how id="seats-how">
            <p>
              Seats are for the whole organization. Active people follow the team filter. Geared does not know who holds a seat, so the list shows the people who last used an agent 30 to 90 days ago. Only admins and leads see the list. OpenCode sends no person, so it shows no active people.
            </p>
          </.how>
        </.card>
      </div>

      <.card
        id="cost-split"
        title={"Spend by #{if @split == "agent", do: "agent", else: "repository"}"}
      >
        <nav id="split-switch" aria-label="Split" class="mb-3">
          <.pill_group>
            <.pill
              :for={{key, label} <- [{"repo", "Repository"}, {"agent", "Agent"}]}
              id={"split-#{key}"}
              active={@split == key}
              patch={Table.with_query(@range, split: key)}
            >
              {label}
            </.pill>
          </.pill_group>
        </nav>
        <.async_result :let={c} assign={@cost_split}>
          <:loading><.loading_card /></:loading>
          <.split_table
            split={@split}
            allocation={if @split == "agent", do: c.agents, else: c.repos}
            total={c.total}
            range={@range}
            access={@access}
          />
        </.async_result>
      </.card>

      <.card id="issues" title="Spend by issue">
        <.async_result :let={issues} assign={@issues}>
          <:loading><.loading_card /></:loading>
          <div :if={issues != []} class="overflow-x-auto">
            <table class="w-full text-sm">
              <thead>
                <tr>
                  <.th>Issue</.th>
                  <.th numeric>Pull requests</.th>
                  <.th numeric>Merged</.th>
                  <.th numeric>Spend, USD</.th>
                </tr>
              </thead>
              <tbody>
                <tr
                  :for={issue <- Enum.take(issues, 12)}
                  id={"issue-#{issue.key || "none"}"}
                  class="border-t border-border transition-colors hover:bg-muted"
                >
                  <td class={["py-2 pr-4 text-xs", is_nil(issue.key) && "text-muted-foreground"]}>
                    {issue.key || "No issue key"}
                  </td>
                  <td class="py-2 pr-4 text-right text-xs tabular-nums">{issue.prs}</td>
                  <td class="py-2 pr-4 text-right text-xs tabular-nums">{issue.merged}</td>
                  <td class="py-2 text-right text-xs tabular-nums">
                    {if issue.cost, do: usd(issue.cost), else: "–"}
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <.empty :if={issues == []}>No agent pull requests in this range.</.empty>
        </.async_result>
        <p class="mt-3 text-xs text-muted-foreground">
          The spend of the sessions of the agent pull requests, by the issue key of each pull request.
        </p>
        <.how id="issues-how">
          <p>
            Issue keys come from the title, body and branch of each agent pull request: ENG-123 style keys, and #123 or owner/repo#123. The cost of a session is split evenly across the issue keys of its pull requests.
          </p>
        </.how>
      </.card>

      <%!-- A member sees the org totals, not the sessions of other people. --%>
      <.card :if={@access.visible == :all} id="top-sessions" title="Sessions with the highest cost">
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
            <dd class="w-24 text-right text-xs tabular-nums">{usd(t.cost)}</dd>
          </div>
        </dl>
        <.empty :if={@s.top_sessions == []} />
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
    </p>
    <p :if={!@burn.budget or @agent} id="burn-budget" class="-mt-2 mb-3 text-sm text-muted-foreground">
      <span :if={!@burn.budget}>
        No budget for this view. <.link navigate={~p"/settings"} class="underline">Set one</.link>.
      </span>
      <span :if={@agent}>All agents, because the budget covers all agents.</span>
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
    <.how id="burn-how" summary="How is the forecast made?">
      <p>
        Geared builds the rest of this month 1,000 times from whole weeks of the last {if @burn.forecast,
          do: @burn.forecast.weeks,
          else: 8} weeks. The dashed line is the median, and the band holds 80% of the results. Next month and next quarter use a straight line through the last {Analytics.Burn.line_min()} to 12 weekly totals. Their band comes from the spread of the weeks around the line.
      </p>
      <p :if={@burn.region}>Public holidays of {@burn.region} count as holidays.</p>
      <p :if={!@burn.region}>
        Public holidays count as normal days. <.link navigate={~p"/settings"} class="underline">Set a holiday region</.link>.
      </p>
    </.how>
    """
  end

  attr :split, :string, required: true
  attr :allocation, :map, required: true
  attr :total, :float, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true

  # The cost by repository or by agent, with the Unassigned row last.
  defp split_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id="cost-split-table" class="w-full text-sm">
        <thead>
          <tr>
            <.th>{if @split == "agent", do: "Agent", else: "Repository"}</.th>
            <.th numeric>Sessions</.th>
            <.th numeric>Cost, USD</.th>
            <.th numeric>Share</.th>
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={row <- @allocation.rows}
            id={"cost-split-#{String.replace(row.name, ~r/[^\w-]/, "-")}"}
            class="border-t border-border"
          >
            <td class="py-2.5 pr-4 text-sm">
              <.link
                :if={@split == "repo"}
                navigate={Filters.path(@range, @access, "/sessions", repo: row.name)}
                class="hover:text-accent-ink"
              >
                {row.name}
              </.link>
              <span :if={@split == "agent"}>{agent_label(row.name)}</span>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{row.sessions}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{usd(row.cost)}</td>
            <td class="py-2.5 text-right tabular-nums">
              {if row.cost, do: share_label(row.cost, @total), else: "–"}
            </td>
          </tr>
          <tr id="cost-split-unassigned" class="border-t border-border text-muted-foreground">
            <td class="py-2.5 pr-4 text-sm">Unassigned</td>
            <td class="py-2.5 pr-4 text-right">–</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{usd(@allocation.unassigned)}</td>
            <td class="py-2.5 text-right tabular-nums">
              {share_label(@allocation.unassigned, @total)}
            </td>
          </tr>
          <tr id="cost-split-total" class="border-t border-border font-medium">
            <td class="py-2.5 pr-4 text-sm">All sessions</td>
            <td class="py-2.5 pr-4 text-right"></td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{usd(@total)}</td>
            <td class="py-2.5 text-right"></td>
          </tr>
        </tbody>
      </table>
    </div>
    <CostViz.coverage
      id="split-coverage"
      noun={if @split == "agent", do: "Agents", else: "Repositories"}
      coverage={@allocation.coverage}
    />
    <p class="mt-3 text-xs text-muted-foreground">
      The whole cost of each session with an event in this range, so it can differ from the spend above.
    </p>
    <.how id="cost-split-how">
      <p>
        The cost of a session includes its requests before the range. The repository of a session comes from its commits and pull requests. A session without them takes the repository where it started. The cost of a session is split evenly across its repositories. Only repositories with a GitHub remote show here. Unassigned is the cost of the sessions without a repository or an agent.
      </p>
    </.how>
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
    <.how :if={@budgets != []} id="budget-months-how">
      <p>
        Actual is the spend of all model requests in the calendar month, at API list price, as for the budget alerts. Difference is actual minus budget. The forecast is for the end of the current month. The table starts at the first month with data. Geared keeps each budget change from the date under the team name. A month before that date uses the first budget that Geared kept, with a *.
      </p>
    </.how>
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

  defp bucket_label(%NaiveDateTime{} = t, "hour"), do: "#{t.hour}h"
  defp bucket_label(%NaiveDateTime{} = t, _), do: Calendar.strftime(t, "%b %-d")
end
