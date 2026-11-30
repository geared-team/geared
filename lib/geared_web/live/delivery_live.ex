defmodule GearedWeb.DeliveryLive do
  @moduledoc """
  The delivery page answers one question: does agent work ship and last?
  It follows the page anatomy of `docs/vision.md`:

  1. The question, as the title.
  2. The answer: the delivered changes with their change from the period
     before, how many were reverted or failed, and the code kept
     (`GearedWeb.Answers.delivery/3`). These numbers come from
     `Geared.Analytics.period/1`, as on the home page, so both pages show
     the same values. One freshness line for the pull request sync.
  3. Breakdown, three charts: the path from session to production, what
     happened to the agent pull requests, and the code kept by days after
     the merge. Then the deliveries by repository, agent and human pull
     requests, verification signals, review load, spend by issue and hook
     coverage.
  4. What to do: the findings of the delivery rules
     (`Geared.Analytics.Trim.delivery_findings/2`).
  5. Rows: one pull request table with an agent and a repository switch,
     paging, export and links.

  The agent switch sets the `agent` page filter, so it filters the whole
  page. The repository switch and the dimensions of a drill link narrow
  the pull request table, and only the table: `slip` keeps the pull
  requests through one step of `Geared.Analytics.SlipFlow`, `escaped=1`
  the reverted or failed ones, and `repo` one repository. The export reads
  the same rows (`export/3`).

  A member sees the pull requests of the org without the sessions or the
  name of a person. Admins and leads see everything.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{SlipFlow, Trim}
  alias GearedWeb.{Answers, Charts, CostViz, Freshness, Leverage, Metrics, Table}

  @dims ~w(slip escaped repo)

  # The bars of "What happened to the agent pull requests": the label and
  # the drill dimensions of each bar.
  @steps [
    {"merged", "Merged", slip: "merged"},
    {"first_pass", "Needed no commit after it opened", slip: "first_pass"},
    {"closed", "Closed without a merge", slip: "closed"},
    {"open", "Open, or not synced yet", slip: "open"},
    {"production", "Reached production", slip: "production"},
    {"escaped", "Reverted or failed after the merge", escaped: "1"}
  ]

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
      %{key: "cost", label: "Cost (USD)", numeric: true, csv: & &1.cost},
      %{key: "survival", label: "Lines kept (%)", numeric: true, csv: &kept(&1.pr)}
    ]
  end

  @doc "All pull requests of the page for `params`, for the CSV export."
  def export(range, access, params) do
    rows = range |> filters(access) |> Analytics.outcomes() |> Map.fetch!(:rows)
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
        params["escaped"] != "1" or flow.escaped,
        is_nil(repo) or row.repo == repo,
        do: row
  end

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
  def handle_event("sync", _params, socket) do
    task =
      Task.Supervisor.async_nolink(Geared.TaskSupervisor, fn ->
        result = Geared.Outcomes.sync()
        %{result | errors: result.errors ++ Geared.Outcomes.Deployments.sync().errors}
      end)

    {:noreply, assign(socket, sync: task.ref, sync_result: nil)}
  end

  def handle_event("repo", %{"repo" => repo}, socket) do
    {:noreply,
     push_patch(socket, to: Table.with_query(socket.assigns.range, repo: blank(repo), page: nil))}
  end

  @impl true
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
        delivery: fn -> Analytics.delivery(filters) end,
        outcomes: fn -> Analytics.outcomes(filters) end,
        curve: fn -> Analytics.survival_curve(filters) end,
        priced: fn -> Analytics.priced(filters) end,
        agents: fn -> Analytics.agents() end,
        synced: fn -> Freshness.pull_requests() end
      })

    %{period: period, outcomes: o, curve: curve} = data
    total = period.overview.total
    flows = SlipFlow.flows(o.rows)

    {rows, table} =
      o.rows
      |> drilled(flows, socket.assigns.drill)
      |> Table.sort(socket.assigns.table, columns())
      |> Table.slice(socket.assigns.table)

    assign(socket,
      answer: Answers.delivery(total, period.previous, period.context),
      total: total,
      coverage: period.overview.coverage,
      findings:
        home_filters
        |> Trim.delivery_findings(period.overview)
        |> Enum.map(&Leverage.with_range(&1, DateRange.query(range))),
      d: data.delivery,
      top: data.delivery.funnel |> hd() |> Map.fetch!(:sessions),
      priced: data.priced,
      o: o,
      steps: steps(flows),
      curve: curve,
      curve_ages: Enum.map(curve, & &1.age),
      curve_values: Map.new(curve, &{{&1.age, "kept"}, round(&1.survival * 100)}),
      agents: data.agents,
      repos: o.rows |> Enum.map(& &1.repo) |> Enum.uniq() |> Enum.sort(),
      rows: rows,
      table: table,
      columns: columns(),
      synced: data.synced
    )
  end

  # The count of each bar of `@steps`, from the flows of the pull requests.
  defp steps(flows) do
    for {key, label, dims} <- @steps do
      count =
        if key == "escaped",
          do: Enum.count(flows, & &1.escaped),
          else: Enum.count(flows, &(key in &1.keys))

      %{key: key, label: label, dims: dims, count: count}
    end
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Delivery">
        Does agent work ship and last?
        <:actions>
          <.button id="sync-button" phx-click="sync" disabled={@sync != nil} variant="primary">
            {if @sync, do: "Reading GitHub…", else: "Sync with GitHub"}
          </.button>
        </:actions>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <section id="answer" class="space-y-2">
        <p id="overall" class="max-w-4xl text-lg font-medium leading-snug text-balance">
          {@answer.lead}
          <.change
            :if={@answer.change}
            id="answer-change"
            change={@answer.change}
            class="align-middle"
          />
          {@answer.rest}
        </p>
        <p id="answer-base" class="max-w-4xl text-xs text-muted-foreground">
          {Metrics.label(:deliveries)}. {Metrics.label(:escaped)}. {Metrics.label(:code_kept)}.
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

      <div class="grid gap-3 lg:grid-cols-3">
        <.card id="funnel" title="From session to production" class="lg:col-span-2">
          <div class="space-y-3">
            <div :for={stage <- @d.funnel}>
              <div class="mb-1 flex items-baseline justify-between gap-3 text-sm">
                <span>{stage.label}</span>
                <span id={"funnel-#{stage.key}"} class="text-xs tabular-nums">
                  <.link
                    :if={stage_dims(stage.key)}
                    navigate={Filters.path(@range, @access, "/sessions", stage_dims(stage.key))}
                    class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {stage.sessions}
                  </.link>
                  <span :if={!stage_dims(stage.key)}>{stage.sessions}</span>
                  <span class="text-muted-foreground">
                    · {share_label(stage.sessions, @top)} · {usd(stage.cost)}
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
          <dl id="lead-times" class="mt-5 grid gap-3 border-t border-border pt-4 sm:grid-cols-4">
            <div
              :for={
                {id, label, value, hint} <- [
                  {"lead-first-commit", "Session start to first commit",
                   @d.lead_times.to_first_commit, nil},
                  {"lead-commit-pr", "First commit to pull request", @d.lead_times.commit_to_pr,
                   "pull requests with an agent commit"},
                  {"lead-pr-merge", "Pull request to merge", @d.lead_times.pr_to_merge, nil},
                  {"lead-production", "First commit to production", @d.lead_times.to_production,
                   "repositories with production deployments"}
                ]
              }
              id={id}
            >
              <dt class="text-xs text-muted-foreground">{label}</dt>
              <dd class="mt-1 text-xl font-semibold tabular-nums">{hours(value)}</dd>
              <dd class="text-[11px] text-muted-foreground">
                median{if hint, do: ", #{hint}"}
              </dd>
            </div>
          </dl>
          <p class="mt-4 text-xs text-muted-foreground">
            Sessions with an event in this range. Cost is the token cost of the sessions in each step, at API list price. Codex cost is estimated from tokens and list prices.
          </p>
          <CostViz.priced id="funnel-priced" priced={@priced} class="mt-1" />
        </.card>

        <.card id="coverage" title="Hook coverage">
          <div class="text-5xl font-bold leading-none tracking-tight">
            {share_label(@coverage.with_hook, @coverage.otel_sessions)}
          </div>
          <p class="mt-3 text-sm text-muted-foreground">
            {@coverage.with_hook} of {@coverage.otel_sessions} Claude Code sessions with a commit in OpenTelemetry also sent the commit through the hook. Codex sends no commit count, so it is not in this number.
          </p>
        </.card>
      </div>

      <Leverage.trim :if={@findings != []} findings={@findings} title="What to do" />

      <.card id="production" title="Deliveries and production">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Repository</.th>
                <.th numeric>{Metrics.name(:deliveries)}</.th>
                <.th numeric>Without a pull request</.th>
                <.th numeric>Reached production</.th>
                <.th numeric>{Metrics.name(:escaped)}</.th>
                <.th>Rule for reverted or failed</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={r <- @total.repos}
                id={"production-#{String.replace(r.repo, ~r/[^\w-]/, "-")}"}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4">
                  <.link
                    navigate={Filters.path(@range, @access, "/sessions", repo: r.repo)}
                    class="hover:text-accent-ink hover:underline"
                  >
                    {r.repo}
                  </.link>
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{r.deliveries}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{r.direct}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  <%= if r.deployed do %>
                    {r.reached}
                    <span class="text-muted-foreground">
                      ({share_label(r.reached, r.deliveries)})
                    </span>
                  <% else %>
                    <span class="text-muted-foreground">no deployments</span>
                  <% end %>
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{r.escaped}</td>
                <td class="py-2.5 text-xs text-muted-foreground">
                  {if r.deployed,
                    do: "Reverted after production, or a failed or rolled back deployment",
                    else: "Reverted, or failed checks on the merged commit"}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@total.repos == []}>
            No agent pull request merged and no agent commit reached the main branch in this range.
          </.empty>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          The changes of the answer above, by repository: agent pull requests merged in this range, and agent commits that reached the main branch without a pull request. Production comes from GitHub deployments to the environments in GEARED_PRODUCTION_ENVIRONMENTS (default: production). A repository without them shows no production numbers.
        </p>
      </.card>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="pull-request-steps" title="What happened to the agent pull requests">
          <p id="stat-opened" class="mb-4 text-sm">
            {Metrics.name(:pull_requests)}: <span class="font-semibold tabular-nums">{@o.opened}</span>, {Metrics.get(
              :pull_requests
            ).base}. {@o.open} open, {@o.merged} merged, {@o.closed} closed.
          </p>
          <div :if={@o.opened > 0} class="space-y-3">
            <div :for={step <- @steps} id={"step-#{step.key}"}>
              <div class="mb-1 flex items-baseline justify-between gap-3 text-sm">
                <span>{step.label}</span>
                <span class="text-xs tabular-nums">
                  <.link
                    id={"step-#{step.key}-link"}
                    patch={Filters.path(@range, @access, "/delivery#pull-requests", step.dims)}
                    class="font-semibold underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {step.count}
                  </.link>
                  <span class="text-muted-foreground">· {share_label(step.count, @o.opened)}</span>
                </span>
              </div>
              <div class="h-3 overflow-hidden rounded-sm bg-muted">
                <div
                  class={[
                    "h-full rounded-sm",
                    if(step.key == "escaped", do: "bg-warning", else: "bg-chart-2")
                  ]}
                  style={"width: #{share(step.count, @o.opened)}%"}
                />
              </div>
            </div>
          </div>
          <.empty :if={@o.opened == 0}>No agent pull requests in this range.</.empty>
          <p class="mt-3 text-xs text-muted-foreground">
            The agent pull requests with a link in this range. Select a count to see its pull requests in the table below. Reached production: only for repositories with a successful production deployment. Reverted or failed follows the rule of each repository in the table above. Direct pushes are not here.
          </p>
        </.card>

        <.card id="code-kept" title="Code kept, by days after the merge">
          <Charts.stacked_columns
            :if={@curve != []}
            id="chart-code-kept"
            buckets={@curve_ages}
            series={[{"kept", Metrics.name(:code_kept), "var(--chart-2)"}]}
            values={@curve_values}
            format={&"#{&1}%"}
            bucket_label={&"Day #{&1}"}
            width={520}
          />
          <.empty :if={@curve == []}>
            Geared measures the code kept on the merge day and again after 7, 30 and 90 days.
          </.empty>
          <p class="mt-3 text-xs text-muted-foreground">
            The share of added lines still in the main branch, by days after the merge, for the {length_prs(
              @curve
            )} agent pull requests merged in this range. The later days have only the older pull requests of the range, so a short range shows few of them. Moved or reformatted lines count as removed.
          </p>
        </.card>
      </div>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="baseline" title="Agent and human pull requests">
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
            Pull requests opened in this range. A human pull request is in the same repositories, and no agent session is linked to it. Pull requests from bots are not here. A pull request from a machine without the agent hook counts as human. Each sync reads human pull requests from the last 30 days, at most 30 for each repository.
          </p>
        </.card>
        <div class="space-y-3">
          <.card id="verification" title="Verification signals">
            <.compare
              agent={@o.agent}
              human={@o.human}
              rows={[
                {"Change test files", @o.agent.test_files, @o.human.test_files, :share},
                {"CI failed before the merge", @o.agent.ci_failed, @o.human.ci_failed, :share},
                {"Quick approval", @o.agent.rubber_stamp, @o.human.rubber_stamp, :share}
              ]}
            />
            <p class="mt-3 text-xs text-muted-foreground">
              Test files: paths with test/, tests/, spec/, __tests__, _test., .test. or _spec. CI: a failed or timed-out check run on one of the last 5 commits, before the merge, of the pull requests with check runs. Quick approval: of the approved pull requests, an approval with no review comments, or an approval at most 5 minutes after the last commit.
            </p>
          </.card>
          <.card id="review-load" title="Review load">
            <.rows rows={[
              {"Reviews per pull request", number(@o.reviews.per_pr), nil, nil},
              {"Median time to first review", hours(@o.reviews.median_hours_to_first), nil, nil},
              {"Pull requests with changes requested", percent(@o.reviews.changes_requested), nil,
               nil},
              {"Reviewed by the busiest reviewer", percent(@o.reviews.top_share),
               if(@access.visible == :all, do: @o.reviews.top_reviewer), nil}
            ]} />
            <p class="mt-3 text-xs text-muted-foreground">
              Agents shift human work to the people who review. One reviewer with most of the reviews is a bottleneck.
            </p>
          </.card>
        </div>
      </div>

      <.card id="issues" title="Spend by issue">
        <div :if={@o.issues != []} class="overflow-x-auto">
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
                :for={issue <- Enum.take(@o.issues, 12)}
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
        <.empty :if={@o.issues == []}>No agent pull requests in this range.</.empty>
        <p class="mt-3 text-xs text-muted-foreground">
          Issue keys come from the title, body and branch of each agent pull request: ENG-123 style keys, and #123 or owner/repo#123. The cost of a session is split evenly across the issue keys of its pull requests.
        </p>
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
        <p :if={@o.not_synced > 0} class="mb-3 text-sm text-muted-foreground">
          {@o.not_synced} pull requests have no GitHub data yet. Click "Sync with GitHub".
        </p>
        <div class="mb-3">
          <Table.tools
            for="pull-request-table"
            export="pull-requests"
            range={@range}
            total={@table.total}
          />
        </div>
        <div class="overflow-x-auto">
          <table id="pull-request-table" class="w-full text-sm">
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
                  <a href={row.url} target="_blank" rel="noopener" class="hover:text-accent-ink">
                    <span class="text-xs text-muted-foreground">
                      {row.repo}#{row.number}
                    </span>
                    <span :if={row.pr} class="block truncate">{row.pr.title}</span>
                  </a>
                  <span
                    :if={@access.visible == :all}
                    class="font-mono text-[11px] text-muted-foreground"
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
                <td class="py-2.5 pr-4"><.state pr={row.pr} /></td>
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
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {if row.cost, do: usd(row.cost), else: "–"}
                </td>
                <td class="py-2.5 text-right text-xs tabular-nums">
                  {kept(row.pr) || "–"}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@o.rows != [] and @rows == []}>
            No pull requests match these filters.
          </.empty>
          <.empty :if={@o.rows == []}>
            No agent pull requests in this range. The agent hook on the setup page reports each
            <code>gh pr create</code>
            and <code>git commit</code>
            of an agent. Click "Sync with GitHub" to find the pull requests of agent commits.
          </.empty>
        </div>
        <Table.pager :if={@rows != []} id="pull-request-pager" table={@table} range={@range} />
        <p class="mt-3 text-xs text-muted-foreground">
          The agent pull requests with a link in this range. Cost: the cost of each session split evenly across its pull requests. Lines kept: the added lines that git blame still gives to the pull request in the main branch.
          <span :if={@access.visible != :all}>
            Admins and leads also see the sessions of each pull request.
          </span>
        </p>
      </.card>
    </Layouts.app>
    """
  end

  attr :agent, :map, required: true
  attr :human, :map, required: true
  attr :rows, :list, required: true, doc: "`{label, agent value, human value, format}`"

  defp compare(assigns) do
    ~H"""
    <table class="w-full text-sm">
      <thead>
        <tr>
          <.th>Metric</.th>
          <.th numeric>
            <span class="inline-flex items-center gap-1.5 whitespace-nowrap">
              <span class="inline-block size-2.5 rounded-sm bg-author-agent" /> Agent, {@agent.prs}
            </span>
          </.th>
          <.th numeric>
            <span class="inline-flex items-center gap-1.5 whitespace-nowrap">
              <span class="inline-block size-2.5 rounded-sm bg-author-human" /> Human, {@human.prs}
            </span>
          </.th>
        </tr>
      </thead>
      <tbody>
        <tr :for={{label, agent, human, format} <- @rows} class="border-t border-border">
          <td class="py-2 pr-4">{label}</td>
          <td
            :for={{value, color} <- [{agent, "bg-author-agent"}, {human, "bg-author-human"}]}
            class="w-28 py-2 pl-2 text-right"
          >
            <span class="text-xs tabular-nums">{format(value, format)}</span>
            <span
              :if={format == :share and is_number(value)}
              class="mt-1 ml-auto block h-1 w-20 overflow-hidden rounded-full bg-muted"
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
    ages = (Map.keys(agent.survival_by_age) ++ Map.keys(human.survival_by_age)) |> Enum.uniq()

    [
      {"Merge rate", agent.merge_rate, human.merge_rate, :share},
      {"Median time to merge", agent.median_hours_to_merge, human.median_hours_to_merge, :hours},
      {"Commits after it opened, mean", agent.commits_after_open, human.commits_after_open,
       :number},
      {"Reviews per pull request", agent.reviews_per_pr, human.reviews_per_pr, :number},
      {"Median time to first review", agent.median_hours_to_first_review,
       human.median_hours_to_first_review, :hours},
      {"Changes requested", agent.changes_requested, human.changes_requested, :share},
      {"Reverted", agent.reverted, human.reverted, :share},
      {"Checks failed on the merge commit", agent.merge_checks_failed, human.merge_checks_failed,
       :share},
      {"Added lines still in the main branch", agent.survival, human.survival, :share}
    ] ++
      for age <- Enum.sort(ages) do
        {"Lines still there after #{age} days", agent.survival_by_age[age],
         human.survival_by_age[age], :share}
      end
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
      "rounded-md px-1.5 py-0.5 text-[11px] font-semibold uppercase tracking-[0.08em]",
      state_class(@pr && @pr.state)
    ]}>
      {(@pr && @pr.state) || "not synced"}
    </span>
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

  defp kept(%{surviving_lines: lines, additions: added}) when is_integer(lines) and added > 0,
    do: round(lines / added * 100)

  defp kept(_pr), do: nil

  defp capped([]), do: ""

  defp capped(repos),
    do: "The cap of human pull requests for each sync left some out in #{Enum.join(repos, ", ")}."

  defp sync_errors([]), do: ""
  defp sync_errors([{_url, :no_token} | _]), do: "No GitHub token. Set GEARED_GITHUB_TOKEN."
  defp sync_errors(errors), do: "#{length(errors)} pull requests could not be read."

  defp dims, do: @dims

  # The chip labels of the drill dimensions: the label of a bar when the
  # step has a bar, else the label of the step of `SlipFlow`.
  defp labels(query) do
    slip = query["slip"]
    bars = for {key, label, [slip: _]} <- @steps, into: %{}, do: {key, label}

    %{
      {"escaped", "1"} => "yes",
      {"slip", slip} =>
        if(slip in SlipFlow.node_keys(), do: bars[slip] || SlipFlow.node_label(slip))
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

  defp length_prs([]), do: 0
  defp length_prs(curve), do: curve |> Enum.map(& &1.prs) |> Enum.max()
end
