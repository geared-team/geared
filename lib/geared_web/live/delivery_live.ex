defmodule GearedWeb.DeliveryLive do
  @moduledoc """
  The delivery page answers one question: which agent changes merged?
  It follows the page anatomy of `docs/archive/vision.md`:

  1. The question, as the title.
  2. The answer: the delivered changes with their change from the period
     before (`GearedWeb.Answers.delivery/3`). These numbers come from
     `Geared.Analytics.period/1`, as on the home page, so both pages show
     the same values. One freshness line for the pull request sync.
  3. Breakdown: the path from session to merge, and agent and human pull
     requests side by side. The page
     warns in one line under the answer when the hook coverage is low
     (`Geared.Analytics.Trim.hooks_ok?/1`). The coverage itself is on the
     data health page.
  4. What to do: the findings of the delivery rules
     (`Geared.Analytics.Trim.delivery_findings/2`).
  5. Rows: one pull request table with an agent and a repository switch,
     paging, export and links.

  The agent switch sets the `agent` page filter, so it filters the whole
  page. The repository switch and the dimensions of a drill link narrow
  the pull request table, and only the table: `slip` keeps the pull
  requests through one step of `Geared.Analytics.SlipFlow`, and `repo`
  one repository. `delivered` lists the pull requests of Delivered
  (`Geared.Analytics.Overview.delivered_urls/2`) in place of the pull
  requests with a link in the range, so the table has a row for each
  delivery, also one that a session linked before the range.
  `delivered=interactive` keeps only the interactive deliveries, the base
  of the leverage ratio. The export
  reads the same rows (`export/3`).

  A member sees the pull requests of the org without the sessions or the
  name of a person. Admins and leads see everything.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Outcomes, SlipFlow, Trim}
  alias GearedWeb.{Answers, CostViz, DeliveryViz, Freshness, Leverage, Metrics, Table}

  @dims ~w(slip repo delivered)
  @delivered %{"1" => :all, "interactive" => :interactive}

  @doc "The columns of the pull request table and of its CSV export."
  def columns do
    [
      %{
        key: "pull_request",
        label: "Pull request",
        numeric: false,
        csv: & &1.url,
        sort: &{&1.repo, &1.number}
      },
      %{key: "agent", label: "Agent", numeric: false, csv: &agent_label(&1.agent)},
      %{
        key: "state",
        label: "State",
        numeric: false,
        csv: &((&1.pr && &1.pr.state) || "not synced")
      },
      %{key: "opened", label: "Opened", numeric: false, csv: & &1.linked_at},
      %{key: "merge", label: "Time to merge (h)", numeric: true, csv: &merge_hours/1},
      %{key: "added", label: "Lines added", numeric: true, csv: &(&1.pr && &1.pr.additions)},
      %{key: "deleted", label: "Lines deleted", numeric: true, csv: &(&1.pr && &1.pr.deletions)},
      %{key: "cost", label: "Token cost (USD)", numeric: true, csv: & &1.cost}
    ]
  end

  @doc "All pull requests of the page for `params`, for the CSV export."
  def export(range, access, params) do
    rows = table_rows(range, access, params) || Analytics.outcomes(filters(range, access)).rows
    rows = drilled(rows, SlipFlow.flows(rows), params)
    {:ok, "pull-requests", columns(), Table.sort(rows, table(params), columns())}
  end

  # The rows of the drill dimensions of `params`. `flows` has one flow for
  # each row, in the same order.
  defp drilled(rows, flows, params) do
    slip = if params["slip"] in SlipFlow.node_keys(), do: params["slip"]
    repo = blank(params["repo"])

    for {row, flow} <- Enum.zip(rows, flows),
        is_nil(slip) or slip in flow.keys,
        is_nil(repo) or row.repo == repo,
        do: row
  end

  # The rows of the deliveries for the `delivered` dimension, or nil. The
  # deliveries have the window of the home page, as the answer.
  defp table_rows(range, access, %{"delivered" => which}) when is_map_key(@delivered, which) do
    urls = range |> DateRange.filters(access) |> Analytics.delivered_urls(@delivered[which])
    Analytics.outcomes(filters(range, access), urls).rows
  end

  defp table_rows(_range, _access, _params), do: nil

  defp table(params), do: Table.params(params, columns(), {"opened", "desc"})

  # Pull requests read data older than the raw rows, so all time starts at 1970.
  defp filters(range, access),
    do: DateRange.filters(range, access, all_since: ~U[1970-01-01 00:00:00Z])

  defp merge_hours(%{pr: %{merged_at: %DateTime{} = merged, opened_at: opened}}),
    do: Float.round(DateTime.diff(merged, opened) / 3600, 1)

  defp merge_hours(_row), do: nil

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, sync: nil, sync_result: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(
      socket,
      params,
      :team,
      &(&1 |> assign(table: table(params), drill: Map.take(params, @dims)) |> load())
    )
  end

  @impl true
  def handle_event("sync", _, %{assigns: %{current_scope: %{demo?: true}}} = socket),
    do: {:noreply, socket}

  def handle_event("sync", _params, socket) do
    task =
      Task.Supervisor.async_nolink(
        Geared.TaskSupervisor,
        Geared.Tenant.wrap(fn ->
          Geared.Operations.exclusive(Geared.Outcomes.Scheduler, fn -> Geared.Outcomes.sync() end)
        end)
      )

    {:noreply, assign(socket, sync: task.ref, sync_result: nil)}
  end

  def handle_event("repo", %{"repo" => repo}, socket) do
    {:noreply,
     push_patch(socket, to: Table.with_query(socket.assigns.range, repo: blank(repo), page: nil))}
  end

  @impl true
  def handle_info({ref, :busy}, %{assigns: %{sync: ref}} = socket) do
    Process.demonitor(ref, [:flush])
    {:noreply, socket |> assign(sync: nil) |> put_flash(:info, "A GitHub sync is in progress.")}
  end

  def handle_info({ref, result}, %{assigns: %{sync: ref}} = socket) do
    Process.demonitor(ref, [:flush])
    {:noreply, socket |> assign(sync: nil, sync_result: result) |> load()}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{assigns: %{sync: ref}} = socket) do
    {:noreply,
     socket |> assign(sync: nil) |> put_flash(:error, "The sync failed. See the server log.")}
  end

  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{range: range, access: access} = socket.assigns
    filters = filters(range, access)
    # The answer has the window of the home page, so both pages show the
    # same numbers. All time starts at the first data there.
    home_filters = DateRange.filters(range, access)

    data =
      Analytics.concurrently(%{
        period: fn -> Analytics.period(home_filters) end,
        waste: fn -> Analytics.waste(home_filters) end,
        delivery: fn -> Analytics.delivery(filters) end,
        outcomes: fn -> Analytics.outcomes(filters) end,
        table_rows: fn -> table_rows(range, access, socket.assigns.drill) end,
        priced: fn -> Analytics.priced(filters) end,
        agents: fn -> Analytics.agents() end,
        synced: fn -> Freshness.pull_requests() end,
        merged: fn -> merged(home_filters) end
      })

    %{period: period, outcomes: o} = data
    total = period.overview.total
    table_rows = data.table_rows || o.rows

    {rows, table} =
      table_rows
      |> drilled(SlipFlow.flows(table_rows), socket.assigns.drill)
      |> Table.sort(socket.assigns.table, columns())
      |> Table.slice(socket.assigns.table)

    assign(socket,
      answer: Answers.delivery(total, period.previous, period.context),
      waste: data.waste,
      coverage: period.overview.coverage,
      findings:
        home_filters
        |> Trim.delivery_findings(period.overview)
        |> Enum.map(&Leverage.with_range(&1, DateRange.query(range))),
      d: data.delivery,
      top: data.delivery.funnel |> hd() |> Map.fetch!(:sessions),
      priced: data.priced,
      o: o,
      agents: data.agents,
      repos: o.rows |> Enum.map(& &1.repo) |> Enum.uniq() |> Enum.sort(),
      breakdown: breakdown(rows, access, range.query["pr_cost"]),
      rows: rows,
      table: table,
      columns: columns(),
      synced: data.synced,
      merged: data.merged
    )
  end

  defp breakdown(rows, %{visible: :all}, url) when is_binary(url) do
    if row = Enum.find(rows, &(&1.url == url)) do
      Outcomes.cost_breakdown(row)
    end
  end

  defp breakdown(_, _, _), do: nil

  # The merged changes of the Delivered number, in the frame of the charts.
  defp merged(filters) do
    changes = Outcomes.merged(filters)
    filters |> DeliveryViz.frame(changes) |> Map.put(:changes, changes)
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Delivery
        <:actions>
          <.button
            :if={!@current_scope.demo?}
            id="sync-button"
            phx-click="sync"
            disabled={@sync != nil}
            variant="primary"
          >
            {if @sync, do: "Reading GitHub…", else: "Sync with GitHub"}
          </.button>
        </:actions>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <section id="answer" data-metric="deliveries" class="metric-summary space-y-2">
        <p id="answer-text" class="text-base font-medium leading-snug">
          <GearedWeb.PageAnswer.no_data_since range={@range} />
          <strong :if={@answer.count > 0} id="delivery-total" class="metric-value">{@answer.count}</strong> {@answer.lead}
          <.change
            :if={@answer.change}
            id="answer-change"
            change={@answer.change}
            class="align-middle"
          />
        </p>
        <.how id="answer-base" class="max-w-4xl">
          <p>{Metrics.label(:deliveries)}.</p>
        </.how>
        <p
          :if={!Trim.hooks_ok?(@coverage)}
          id="coverage-warning"
          class="flex max-w-4xl gap-2 rounded-lg bg-warning/10 p-2 text-sm text-warning"
        >
          <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />
          <span>
            Only {@coverage.with_hook} of {@coverage.otel_sessions} Claude Code sessions with a commit sent it through the hook, so these numbers miss commits.
            <.link navigate={~p"/data-health"} class="underline">See data health</.link>
          </span>
        </p>
        <div id="freshness" class="flex flex-wrap items-center gap-x-3 gap-y-1">
          <Freshness.pull_requests_line id="pull-requests-synced" data={@synced} />
        </div>
        <p :if={@sync_result} id="sync-result" class="text-xs">
          Read {@sync_result.fetched} pull requests, {@sync_result.humans} of them human, in {Float.round(
            @sync_result.milliseconds / 1000,
            1
          )} s. {capped(@sync_result.capped)} {sync_errors(@sync_result.errors)}
        </p>
      </section>

      <GearedWeb.ChartLinks.explore section={:delivery} range={@range} access={@access} />

      <.card id="change-costs" title="Session token cost per merge, by agent">
        <.empty :if={@merged.changes == []} range={@range}>
          No agent change merged in this range.
        </.empty>
        <div :if={@merged.changes != []}>
          <p
            :if={DeliveryViz.cost_text(@merged.changes)}
            id="change-costs-headline"
            class="mb-1 max-w-4xl text-base font-medium text-balance"
          >
            {DeliveryViz.cost_text(@merged.changes)}
          </p>
          <p
            :if={DeliveryViz.split_text(@merged.changes)}
            id="change-costs-split"
            class="mb-2 max-w-4xl text-sm text-muted-foreground"
          >
            {DeliveryViz.split_text(@merged.changes)}
          </p>
          <p class="mb-2 text-xs text-muted-foreground">
            Each dot is a merged PR. Session costs split equally across PRs. Home also includes unmerged work.
          </p>
          <DeliveryViz.cost_dots
            id="chart-change-costs"
            changes={@merged.changes}
            since={@merged.since}
            until={@merged.until}
            bucket={@merged.bucket}
            markers={@merged.markers}
          />
          <p class="mt-1 text-xs text-muted-foreground">
            Lines show averages by {@merged.bucket}. Hollow points mark fewer than 5 PRs.
            <span :if={@priced.estimated > 0}>Some costs use token counts and list prices.</span>
            <span :if={@merged.markers != []}>Dashed lines mark changes.</span>
          </p>
        </div>
      </.card>

      <.card id="funnel" title="From session to merge">
        <div class="space-y-3">
          <div :for={stage <- @d.funnel}>
            <div class="mb-1 flex items-baseline justify-between gap-3 text-sm">
              <span>{stage.label}</span>
              <span
                id={"funnel-#{stage.key}"}
                class="inline-flex flex-wrap justify-end gap-x-3 text-xs tabular-nums"
              >
                <.link
                  :if={stage_dims(stage.key)}
                  navigate={Filters.path(@range, @access, "/sessions", stage_dims(stage.key))}
                  class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                >
                  {stage.sessions}
                </.link>
                <span :if={!stage_dims(stage.key)}>{stage.sessions}</span>
                <span class="text-muted-foreground">
                  {share_label(stage.sessions, @top)}
                </span>
                <span class="text-muted-foreground">
                  {usd(stage.cost)}
                </span>
              </span>
            </div>
            <div class="h-3 overflow-hidden rounded-sm bg-muted">
              <div
                class="h-full rounded-sm bg-accent-ink"
                style={"width: #{share(stage.sessions, @top)}%"}
              />
            </div>
          </div>
        </div>
        <dl id="lead-times" class="mt-5 grid gap-3 border-t border-border pt-4 sm:grid-cols-3">
          <div
            :for={
              {id, label, value, hint} <- [
                {"lead-first-commit", "Session start to first commit", @d.lead_times.to_first_commit,
                 nil},
                {"lead-commit-pr", "First commit to pull request", @d.lead_times.commit_to_pr,
                 "pull requests with an agent commit"},
                {"lead-pr-merge", "Pull request to merge", @d.lead_times.pr_to_merge, nil}
              ]
            }
            id={id}
          >
            <dt class="text-xs text-muted-foreground">{label}</dt>
            <dd class="mt-1 text-2xl font-semibold tabular-nums">{hours(value)}</dd>
            <dd class="text-xs text-muted-foreground">
              median{if hint, do: ", #{hint}"}
            </dd>
          </div>
        </dl>
        <CostViz.waste
          id="delivery-waste"
          waste={@waste}
          href={Filters.path(@range, @access, "/waste")}
          class="mt-4"
        />
        <p class="mt-2 text-xs text-muted-foreground">
          Sessions with events in this period. Token cost uses agent estimates or API list prices.
        </p>
        <.how id="funnel-how">
          <p>Codex cost is estimated from tokens and list prices.</p>
        </.how>
        <CostViz.priced id="funnel-priced" priced={@priced} class="mt-1" />
      </.card>

      <Leverage.trim :if={@findings != []} here={@range.path} findings={@findings} title="What to do" />

      <.card class="@container" id="baseline" title="Agent and human pull requests">
        <.compare
          :if={@o.human.prs > 0}
          agent={@o.agent}
          human={@o.human}
          rows={baseline_rows(@o.agent, @o.human)}
        />
        <.empty :if={@o.human.prs == 0}>
          No human pull requests in the repositories of these agent pull requests and this range. Click "Sync with GitHub" to read them.
        </.empty>
        <p class="mt-3 text-xs text-muted-foreground">
          Pull requests opened in this range, in the same repositories.
        </p>
        <.how id="baseline-how">
          <p>
            A human pull request has no linked agent session. Pull requests from bots are not here. A pull request from a machine without the agent hook counts as human. Each sync reads human pull requests from the last 30 days, at most 30 for each repository.
          </p>
        </.how>
      </.card>

      <.card id="pull-requests" title="Pull requests">
        <div class="mb-3 flex flex-wrap items-center gap-3">
          <.pill_group>
            <.pill
              id="agent-all"
              active={is_nil(@access.agent)}
              patch={Table.with_query(@range, agent: nil, page: nil)}
            >
              All agents
            </.pill>
            <.pill
              :for={agent <- @agents}
              id={"agent-#{agent}"}
              active={@access.agent == agent}
              patch={Table.with_query(@range, agent: agent, page: nil)}
            >
              {agent_label(agent)}
            </.pill>
          </.pill_group>
          <form :if={@repos != []} id="repo-switch" phx-change="repo" class="w-64">
            <.input
              type="select"
              name="repo"
              id="repo-switch-select"
              value={@range.query["repo"] || ""}
              options={[{"All repositories", ""} | Enum.map(@repos, &{&1, &1})]}
            />
          </form>
        </div>
        <div class="mb-3">
          <Filters.bar
            id="pull-request-filters"
            range={@range}
            access={@access}
            dims={dims()}
            labels={labels(@range.query)}
            page_filters={false}
          />
        </div>
        <div>
          <p
            :if={@o.not_synced > 0 and !@current_scope.demo?}
            class="mb-3 text-sm text-muted-foreground"
          >
            {@o.not_synced} pull requests have no GitHub data yet. Click "Sync with GitHub".
          </p>
          <.cost_detail :if={@breakdown} detail={@breakdown} range={@range} />
          <div class="mb-3">
            <Table.tools
              for="pull-request-table"
              export="pull-requests"
              range={@range}
              total={@table.total}
            />
          </div>
          <div class="overflow-x-auto">
            <table id="pull-request-table" phx-hook="MobileTable" class="w-full text-sm">
              <thead>
                <tr>
                  <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
                </tr>
              </thead>
              <tbody>
                <tr
                  :for={row <- @rows}
                  class="border-t border-border transition-colors hover:bg-muted"
                >
                  <td class="max-w-md py-2.5 pr-4">
                    <Table.mobile_toggle
                      id={"pr-details-#{row.repo}-#{row.number}"}
                      label={"#{row.repo}##{row.number}"}
                    />
                    <a href={row.url} target="_blank" rel="noopener" class="hover:text-accent-ink">
                      <span class="text-xs text-muted-foreground">
                        {row.repo}#{row.number}
                      </span>
                      <span :if={row.pr} class="block md:truncate">{row.pr.title}</span>
                    </a>
                    <span
                      :if={@access.visible == :all}
                      class="font-mono text-xs text-muted-foreground"
                    >
                      <.link
                        :for={id <- row.sessions}
                        navigate={~p"/sessions/#{id}"}
                        class="mr-2 hover:text-accent-ink"
                      >
                        {String.slice(id, 0, 8)}
                      </.link>
                    </span>
                  </td>
                  <td class="py-2.5 pr-4">{agent_label(row.agent)}</td>
                  <td data-summary class="py-2.5 pr-4"><.state pr={row.pr} /></td>
                  <td class="py-2.5 pr-4 text-xs text-muted-foreground">
                    {ago(row.linked_at)}
                  </td>
                  <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                    {merge_hours(row) || "–"}
                  </td>
                  <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                    {(row.pr && row.pr.additions) || "–"}
                  </td>
                  <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                    {(row.pr && row.pr.deletions) || "–"}
                  </td>
                  <td data-summary class="py-2.5 text-right text-xs tabular-nums">
                    <.link
                      :if={@access.visible == :all}
                      id={"pr-cost-#{String.replace(row.repo, "/", "-")}-#{row.number}"}
                      patch={Table.with_query(@range, pr_cost: row.url) <> "#pr-cost-detail"}
                      aria-label={"Cost breakdown for #{row.repo}##{row.number}: #{usd(row.cost)}"}
                      class="text-accent-ink underline underline-offset-4"
                    >
                      {usd(row.cost)}
                    </.link>
                    <span :if={@access.visible != :all}>{usd(row.cost)}</span>
                  </td>
                </tr>
              </tbody>
            </table>
            <.empty :if={@o.rows != [] and @rows == []}>
              No pull requests match these filters.
            </.empty>
            <.empty :if={@o.rows == []} range={@range}>
              No agent pull requests in this range. The agent hook on the setup page reports each
              <code>gh pr create</code>
              of an agent, and "Sync with GitHub" finds the pull requests of agent commits.
            </.empty>
          </div>
          <Table.pager :if={@rows != []} id="pull-request-pager" table={@table} range={@range} />
          <p class="mt-3 text-xs text-muted-foreground">
            The agent pull requests with a link in this range.
            <span :if={@access.visible != :all}>
              Admins and leads also see the sessions of each pull request.
            </span>
          </p>
          <.how id="pull-requests-how">
            <p>
              Geared splits each session’s cost equally across its pull requests. The Token cost column shows each pull request’s share.
            </p>
          </.how>
        </div>
      </.card>
    </Layouts.app>
    """
  end

  attr :agent, :map, required: true
  attr :human, :map, required: true
  attr :rows, :list, required: true, doc: "`{label, agent value, human value, format}`"

  defp compare(assigns) do
    ~H"""
    <table class="w-full text-sm @max-sm:[&_th]:pr-0">
      <thead>
        <tr>
          <.th>Metric</.th>
          <.th numeric>
            <span class="inline-block size-2 rounded-sm bg-author-agent @sm:size-2.5" /> Agent,
            <span class="block tabular-nums @sm:inline">{@agent.prs}</span>
          </.th>
          <.th numeric>
            <span class="inline-block size-2 rounded-sm bg-author-human @sm:size-2.5" /> Human,
            <span class="block tabular-nums @sm:inline">{@human.prs}</span>
          </.th>
        </tr>
      </thead>
      <tbody>
        <tr :for={{label, agent, human, format} <- @rows} class="border-t border-border">
          <td class="py-2 pr-2 @sm:pr-4">{label}</td>
          <td
            :for={{value, color} <- [{agent, "bg-author-agent"}, {human, "bg-author-human"}]}
            class="w-[4.25rem] py-2 pl-1 text-right @sm:w-28 @sm:pl-2"
          >
            <span class="text-xs tabular-nums">{format(value, format)}</span>
            <span
              :if={format == :share and is_number(value)}
              class="mt-1 ml-auto block h-1 w-full max-w-20 overflow-hidden rounded-full bg-muted"
            >
              <span
                class={["block h-full rounded-full", color]}
                style={"width: #{round(value * 100)}%"}
              />
            </span>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  defp baseline_rows(agent, human) do
    [
      {"Merge rate", agent.merge_rate, human.merge_rate, :share},
      {"Median time to merge", agent.median_hours_to_merge, human.median_hours_to_merge, :hours},
      {"Commits after it opened, mean", agent.commits_after_open, human.commits_after_open,
       :number},
      {"Reviews per pull request", agent.reviews_per_pr, human.reviews_per_pr, :number},
      {"Median time to first review", agent.median_hours_to_first_review,
       human.median_hours_to_first_review, :hours},
      {"Changes requested", agent.changes_requested, human.changes_requested, :share}
    ]
  end

  defp format(value, :share), do: percent(value)
  defp format(value, :hours), do: hours(value)
  defp format(value, :number), do: number(value)

  defp number(nil), do: "–"
  defp number(n), do: "#{Float.round(n * 1.0, 1)}"

  attr :pr, :any, required: true

  defp state(assigns) do
    ~H"""
    <span class={[
      "rounded-md px-1.5 py-0.5 text-xs font-semibold",
      state_class(@pr && @pr.state)
    ]}>
      {(@pr && @pr.state) || "not synced"}
    </span>
    """
  end

  defp cost_detail(assigns) do
    ~H"""
    <section id="pr-cost-detail" class="mb-4 scroll-mt-24 rounded-lg border border-border p-4 text-sm">
      <div class="flex flex-wrap items-center justify-between gap-2">
        <h3 class="break-all font-semibold">
          {@detail.row.repo}#{@detail.row.number} · {usd(@detail.row.cost)}
        </h3>
        <.link
          id="close-pr-cost"
          patch={Table.with_query(@range, pr_cost: nil) <> "#pull-request-table"}
          class="text-accent-ink underline"
        >Back to pull requests</.link>
      </div>
      <p class="mt-1 text-xs text-muted-foreground">
        Each session contributes its full cost divided by all linked PRs, including those outside this period.
        Prices can include estimates. Totals use unrounded amounts.
      </p>
      <div :if={@detail.agents != []} class="mt-3 grid gap-4 sm:grid-cols-2">
        <div
          :for={{label, rows} <- [{"Agent", @detail.agents}, {"Model", @detail.models}]}
          id={"pr-cost-" <> String.downcase(label)}
        >
          <h4 class="font-medium">{label}</h4>
          <dl>
            <div :for={item <- rows} class="flex justify-between gap-2">
              <dt class="min-w-0 break-all">
                {if label == "Agent", do: agent_label(item.name), else: item.name || "Unknown model"}
              </dt>
              <dd class="shrink-0 tabular-nums">{usd(item.cost)}</dd>
            </div>
          </dl>
        </div>
      </div>
      <div class="mt-2 divide-y divide-border">
        <div :for={session <- @detail.sessions} class="py-3">
          <div class="flex flex-wrap justify-between gap-2 font-medium">
            <.link
              navigate={~p"/sessions/#{session.id}?#{DateRange.query(@range)}"}
              class="break-all text-accent-ink underline"
            >
              Session {session.id}
            </.link>
            <span class="tabular-nums">
              <span :if={session.prs > 1} class="text-xs text-muted-foreground">1 of {session.prs} PRs · </span>
              {usd(session.cost)}
            </span>
          </div>
          <p :if={session.lines == []} class="mt-1 text-muted-foreground">
            No model requests recorded.
          </p>
          <div
            :for={line <- session.lines}
            class="mt-1 flex justify-between gap-2 text-muted-foreground"
          >
            <span class="min-w-0 break-words">
              {agent_label(line.agent)} · {line.model || "Unknown model"}
              <span :if={line.missing > 0} class="text-xs"> · Unpriced requests: {line.missing}</span>
            </span>
            <span class="shrink-0 tabular-nums">{usd(line.cost)}</span>
          </div>
        </div>
      </div>
    </section>
    """
  end

  defp state_class("merged"), do: "bg-success/15 text-success"
  defp state_class("closed"), do: "bg-destructive/15 text-destructive"
  defp state_class(_), do: "bg-muted text-muted-foreground"

  defp percent(nil), do: "–"
  defp percent(rate), do: "#{round(rate * 100)}%"

  defp hours(nil), do: "–"
  defp hours(h) when h < 1, do: "#{round(h * 60)} min"
  defp hours(h) when h < 48, do: "#{Float.round(h * 1.0, 1)} h"
  defp hours(h), do: "#{Float.round(h / 24, 1)} d"

  defp capped([]), do: ""

  defp capped(repos),
    do: "The cap of human pull requests for each sync left some out in #{Enum.join(repos, ", ")}."

  defp sync_errors([]), do: ""

  defp sync_errors([{_url, :no_token} | _]) do
    GearedWeb.Answers.github_setup(Geared.Tenant.id())
  end

  defp sync_errors(errors), do: "#{length(errors)} pull requests could not be read."

  defp dims, do: @dims

  # The chip labels of the drill dimensions: the label of the step of
  # `SlipFlow`, and the deliveries.
  defp labels(query) do
    slip = query["slip"]

    %{
      {"slip", slip} => if(slip in SlipFlow.node_keys(), do: SlipFlow.node_label(slip)),
      {"delivered", "1"} => "Merged in this range",
      {"delivered", "interactive"} => "Merged in this range from interactive sessions"
    }
  end

  # The sessions list has the rows of these funnel steps. The commits of
  # the funnel come from the hook, those of the list from all rows, so the
  # steps with a commit have no link.
  defp stage_dims(:all), do: []
  defp stage_dims(:pull_request), do: [outcome: "pull_request"]
  defp stage_dims(_key), do: nil

  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value) when is_binary(value), do: value
  defp blank(_value), do: nil
end
