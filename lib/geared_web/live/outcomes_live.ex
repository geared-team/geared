defmodule GearedWeb.OutcomesLive do
  @moduledoc "Shows what happened to the pull requests that agents opened."

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.CostQuality
  alias GearedWeb.{Charts, CostViz, Viz}

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"all", "All time", nil}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges, sync: nil, sync_result: nil, unit: :agent)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    authorize(socket, params, :team, &(&1 |> assign(range: range) |> load()))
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

  def handle_event("quadrant-unit", %{"unit" => unit}, socket) do
    unit = Enum.find(CostQuality.units(), :agent, &(Atom.to_string(&1) == unit))
    {:noreply, socket |> assign(unit: unit) |> quadrant()}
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
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()
    since = if days, do: DateTime.add(now, -days * 86_400), else: ~U[1970-01-01 00:00:00Z]
    curve = Analytics.survival_curve(socket.assigns.access)
    filters = Map.merge(socket.assigns.access, %{since: since, until: now})
    o = Analytics.outcomes(filters)

    assign(socket,
      withheld: Geared.Analytics.Privacy.withheld?(filters),
      curve: curve,
      curve_ages: Enum.map(curve, & &1.age),
      curve_values: Map.new(curve, &{{&1.age, "survival"}, round(&1.survival * 100)}),
      o: o,
      slip: Analytics.SlipFlow.flows(o.rows),
      filters: filters
    )
    |> quadrant()
  end

  # Only the model unit needs a query: the model of each pull request.
  defp quadrant(%{assigns: a} = socket) do
    models = if a.unit == :model, do: CostQuality.main_models(a.filters, a.o.rows), else: %{}
    assign(socket, quadrant: CostQuality.quadrant(a.o.rows, a.slip, a.unit, models))
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)
  def render(%{withheld: true} = assigns), do: Layouts.withheld(assigns, "/outcomes")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Outcomes">
        Agent pull requests
        <:subtitle>
          What happened to the pull requests that Claude Code and Codex opened: merged, closed or still open, and what they cost.
        </:subtitle>
        <:actions>
          <.button id="sync-button" phx-click="sync" disabled={@sync != nil} variant="primary">
            {if @sync, do: "Reading GitHub…", else: "Sync with GitHub"}
          </.button>
        </:actions>
      </.page_header>

      <p :if={@sync_result} id="sync-result" class="text-xs">
        Read {@sync_result.fetched} pull requests, {@sync_result.humans} of them human, in {Float.round(
          @sync_result.milliseconds / 1000,
          1
        )} s. {capped(@sync_result.capped)} {sync_errors(@sync_result.errors)}
      </p>

      <div>
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/outcomes?#{%{range: key}}"}
          >
            {label}
          </.pill>
        </.pill_group>
      </div>

      <section id="outcome-totals" class="grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-5">
        <.stat
          id="stat-opened"
          label="Agent pull requests"
          value={"#{@o.opened}"}
          hint={"#{@o.open} open, #{@o.merged} merged, #{@o.closed} closed"}
        />
        <.stat
          id="stat-merge-rate"
          label="Merge rate"
          value={percent(@o.merge_rate)}
          hint={"merged of #{@o.merged + @o.closed} merged or closed"}
        />
        <.stat
          id="stat-time-to-merge"
          label="Median time to merge"
          value={hours(@o.median_hours_to_merge)}
        />
        <.stat
          id="stat-cost-per-merged"
          label="Cost per merged PR"
          value={if @o.cost_per_merged, do: usd(@o.cost_per_merged), else: "–"}
          hint="estimated: session cost split across its pull requests"
        />
        <.stat
          id="stat-survival"
          label="Code survival"
          value={percent(@o.survival)}
          hint={survival_hint(@o)}
        />
      </section>

      <.card id="slip-flow" title="Where the pull requests went">
        <.slip_flow flows={@slip} />
      </.card>

      <.card id="cost-quality" title="Cost and quality">
        <div class="mb-3 flex flex-wrap items-center gap-2 text-xs">
          <span class="text-muted-foreground">One dot for each:</span>
          <.pill_group>
            <button
              :for={unit <- CostQuality.units()}
              id={"quadrant-by-#{unit}"}
              type="button"
              phx-click="quadrant-unit"
              phx-value-unit={unit}
              aria-pressed={to_string(unit == @unit)}
              class="rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground aria-pressed:bg-primary aria-pressed:text-primary-foreground aria-pressed:shadow-primary"
            >
              {unit}
            </button>
          </.pill_group>
        </div>
        <CostViz.quadrant id="quadrant" quadrant={@quadrant} unit={@unit} />
        <p class="mt-2 text-xs text-muted-foreground">
          A delivery is a merged pull request of this range, and the dashed lines are the medians when there are two dots or more.
        </p>
      </.card>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="review-load" title="Review load">
          <.rows rows={[
            {"Reviews per pull request", number(@o.reviews.per_pr), nil, nil},
            {"Median time to first review", hours(@o.reviews.median_hours_to_first), nil, nil},
            {"Pull requests with changes requested", percent(@o.reviews.changes_requested), nil, nil},
            {"Reviewed by the busiest reviewer", percent(@o.reviews.top_share),
             @o.reviews.top_reviewer, nil}
          ]} />
          <p class="mt-3 text-xs text-muted-foreground">
            Agents shift human work to the people who review. One reviewer with most of the reviews is a bottleneck.
          </p>
        </.card>
        <.card id="survival-curve" title="Code survival by age">
          <Charts.stacked_columns
            :if={@curve != []}
            id="chart-survival"
            buckets={@curve_ages}
            series={[{"survival", "Survival", "var(--chart-2)"}]}
            values={@curve_values}
            format={&"#{&1}%"}
            bucket_label={&"day #{&1}"}
            width={520}
          />
          <.empty :if={@curve == []}>
            Geared measures survival on the merge day and again after 7, 30 and 90 days.
          </.empty>
          <p class="mt-3 text-xs text-muted-foreground">
            The share of added lines still in the default branch, by days after the merge.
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
        </.card>
        <div class="space-y-3">
          <.card id="verification" title="Verification signals">
            <.compare
              agent={@o.agent}
              human={@o.human}
              rows={[
                {"Change test files", @o.agent.test_files, @o.human.test_files, :share},
                {"CI failed before the merge", @o.agent.ci_failed, @o.human.ci_failed, :share},
                {"Approval may be a rubber stamp", @o.agent.rubber_stamp, @o.human.rubber_stamp,
                 :share}
              ]}
            />
            <p class="mt-3 text-xs text-muted-foreground">
              Test files: paths with test/, tests/, spec/, __tests__, _test., .test. or _spec. CI: a failed or timed-out check run on one of the last 5 commits, before the merge, of the pull requests with check runs. Rubber stamp: of the approved pull requests, an approval with no review comments, or an approval at most 5 minutes after the last commit.
            </p>
          </.card>
          <.card id="issues" title="Spend by issue">
            <div :if={@o.issues != []} class="overflow-x-auto">
              <table class="w-full text-sm">
                <thead>
                  <tr>
                    <.th>Issue</.th>
                    <.th numeric>PRs</.th>
                    <.th numeric>Merged</.th>
                    <.th numeric>Spend, USD</.th>
                  </tr>
                </thead>
                <tbody>
                  <tr
                    :for={issue <- Enum.take(@o.issues, 12)}
                    class="border-t border-border transition-colors hover:bg-muted"
                  >
                    <td class={[
                      "py-2 pr-4 text-xs",
                      is_nil(issue.key) && "text-muted-foreground"
                    ]}>
                      {issue.key || "No issue key"}
                    </td>
                    <td class="py-2 pr-4 text-right text-xs tabular-nums">{issue.prs}</td>
                    <td class="py-2 pr-4 text-right text-xs tabular-nums">
                      {issue.merged}
                    </td>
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
        </div>
      </div>

      <.card id="pull-requests" title="Pull requests">
        <p :if={@o.not_synced > 0} class="mb-3 text-sm text-muted-foreground">
          {@o.not_synced} pull requests have no GitHub data yet. Click "Sync with GitHub".
        </p>
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Pull request</.th>
                <.th>Agent</.th>
                <.th>State</.th>
                <.th>Opened</.th>
                <.th numeric>Time to merge</.th>
                <.th numeric>Lines</.th>
                <.th numeric>Cost, USD</.th>
                <.th numeric>Survival</.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={row <- @o.rows}
                class="border-t border-border transition-colors hover:bg-muted"
              >
                <td class="max-w-md py-2.5 pr-4">
                  <a href={row.url} target="_blank" rel="noopener" class="hover:text-accent-ink">
                    <span class="text-xs text-muted-foreground">
                      {row.repo}#{row.number}
                    </span>
                    <span :if={row.pr} class="block truncate">{row.pr.title}</span>
                  </a>
                  <span class="font-mono text-[11px] text-muted-foreground">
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
                  {if row.pr && row.pr.merged_at,
                    do: hours(DateTime.diff(row.pr.merged_at, row.pr.opened_at) / 3600),
                    else: "–"}
                </td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {if row.pr && row.pr.additions,
                    do: "+#{row.pr.additions} / -#{row.pr.deletions}",
                    else: "–"}
                </td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {if row.cost, do: usd(row.cost), else: "–"}
                </td>
                <td class="py-2.5 text-right text-xs tabular-nums">
                  {survival(row.pr)}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@o.rows == []}>
            No agent pull requests in this range. The agent hook on the setup page reports each
            <code>gh pr create</code>
            and <code>git commit</code>
            of an agent. Click "Sync with GitHub" to find the pull requests of agent commits.
          </.empty>
        </div>
      </.card>

      <section id="outcome-notes" class="max-w-3xl space-y-2 text-sm text-muted-foreground">
        <p>
          Merge rate counts only pull requests that are merged or closed. Cost per merged pull request splits the cost of each session evenly across the pull requests that it opened. Code survival counts the added lines that git blame still gives to the pull request in the default branch, so moved or reformatted lines count as removed.
        </p>
        <p>
          A human pull request is a pull request in the same repositories, opened in the same range, that no agent session is linked to. Pull requests from bots are not in the baseline. A pull request from a machine without the agent hook counts as human. Each sync reads human pull requests from the last 30 days, at most 30 for each repository. The numbers show what happened, not why.
        </p>
      </section>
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
      {"Commits after open, mean", agent.commits_after_open, human.commits_after_open, :number},
      {"Reviews per pull request", agent.reviews_per_pr, human.reviews_per_pr, :number},
      {"Median time to first review", agent.median_hours_to_first_review,
       human.median_hours_to_first_review, :hours},
      {"Changes requested", agent.changes_requested, human.changes_requested, :share},
      {"Reverted", agent.reverted, human.reverted, :share},
      {"Merge checks failed", agent.merge_checks_failed, human.merge_checks_failed, :share},
      {"Code survival", agent.survival, human.survival, :share}
    ] ++
      for age <- Enum.sort(ages) do
        {"Survival at day #{age}", agent.survival_by_age[age], human.survival_by_age[age], :share}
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

  defp survival(%{surviving_lines: lines, additions: added}) when is_integer(lines) and added > 0,
    do: "#{round(lines / added * 100)}%"

  defp survival(_pr), do: "–"

  defp survival_hint(%{survival_checked: 0}), do: "added lines still in the default branch"

  defp survival_hint(o),
    do:
      "added lines still in the default branch, #{o.survival_checked} PRs, median #{round(o.survival_median_age_days)} days after merge"

  defp capped([]), do: ""

  defp capped(repos),
    do: "The cap of human pull requests for each sync left some out in #{Enum.join(repos, ", ")}."

  defp sync_errors([]), do: ""
  defp sync_errors([{_url, :no_token} | _]), do: "No GitHub token. Set GEARED_GITHUB_TOKEN."
  defp sync_errors(errors), do: "#{length(errors)} pull requests could not be read."

  attr :flows, :list, required: true

  defp slip_flow(assigns) do
    merged = Enum.count(assigns.flows, & &1.merged)
    escaped = Enum.count(assigns.flows, & &1.escaped)

    charts =
      for {m, format} <- [count: &Integer.to_string(round(&1)), cost: &usd/1],
          do: {m, format, Analytics.SlipFlow.chart(assigns.flows, m)}

    assigns = assign(assigns, merged: merged, escaped: escaped, charts: charts)

    ~H"""
    <%= if @flows == [] do %>
      <.empty>No agent pull requests in this range.</.empty>
    <% else %>
      <div class="flex flex-wrap items-center justify-between gap-2">
        <p id="slip-escapes" class="text-sm">
          Escaped: <span class="font-semibold tabular-nums">{@escaped}</span>
          of {@merged} merged pull requests{if @merged > 0,
            do: ", #{round(@escaped / @merged * 100)}%"}, by the escape rule of each repository.
        </p>
        <.pill_group>
          <button
            :for={{m, label} <- [count: "Count", cost: "Dollars"]}
            id={"slip-by-#{m}"}
            type="button"
            aria-pressed={to_string(m == :count)}
            class="slip-measure rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground aria-pressed:bg-primary aria-pressed:text-primary-foreground aria-pressed:shadow-primary"
            phx-click={
              JS.set_attribute({"aria-pressed", "false"}, to: ".slip-measure")
              |> JS.hide(to: ".slip-chart")
              |> JS.show(to: "#slip-flow-#{m}")
              |> JS.set_attribute({"aria-pressed", "true"})
            }
          >
            {label}
          </button>
        </.pill_group>
      </div>
      <div
        :for={{m, format, chart} <- @charts}
        id={"slip-flow-#{m}"}
        class={["slip-chart mt-3", m != :count && "hidden"]}
      >
        <Viz.sankey
          :if={chart.total > 0}
          id={"slip-sankey-#{m}"}
          chart={chart}
          label={"Agent pull requests by #{if m == :count, do: "count", else: "cost"}"}
          format={format}
          waste="Escape"
        />
        <.empty :if={chart.total == 0}>No cost for these pull requests.</.empty>
      </div>
    <% end %>
    <p class="mt-2 text-xs text-muted-foreground">
      The agent pull requests with a link in this range, from the first commit to the end. Direct pushes are not here. First pass: no commit after the pull request opened. Production: only for repositories with a successful production deployment. The end follows the escape rule of each repository, and the end nodes of an escape are orange. Under the merge rule, failed checks on the merge commit are an escape. Under the production rule, they are not. Dollars: the session cost split evenly across its pull requests.
    </p>
    """
  end
end
