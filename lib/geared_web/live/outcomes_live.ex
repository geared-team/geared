defmodule GearedWeb.OutcomesLive do
  @moduledoc "Shows what happened to the pull requests that agents opened."

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}
  alias GearedWeb.Charts

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"all", "All time", nil}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges, sync: nil, sync_result: nil)}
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

    assign(socket,
      curve: curve,
      curve_ages: Enum.map(curve, & &1.age),
      curve_values: Map.new(curve, &{{&1.age, "survival"}, round(&1.survival * 100)}),
      o: Analytics.outcomes(Map.merge(socket.assigns.access, %{since: since, until: now}))
    )
  end

  @impl true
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

      <p :if={@sync_result} id="sync-result" class="font-mono text-xs">
        Read {@sync_result.fetched} pull requests in {Float.round(@sync_result.milliseconds / 1000, 1)} s. {sync_errors(
          @sync_result.errors
        )}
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

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="review-load" title="Review load">
          <.rows rows={[
            {"Reviews per pull request",
             if(@o.reviews.per_pr, do: "#{Float.round(@o.reviews.per_pr, 1)}", else: "–"), nil, nil},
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
                    <span class="font-mono text-xs text-muted-foreground">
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
                <td class="py-2.5 pr-4 font-mono text-xs text-muted-foreground">
                  {ago(row.linked_at)}
                </td>
                <td class="py-2.5 pr-4 text-right font-mono text-xs tabular-nums">
                  {if row.pr && row.pr.merged_at,
                    do: hours(DateTime.diff(row.pr.merged_at, row.pr.opened_at) / 3600),
                    else: "–"}
                </td>
                <td class="py-2.5 pr-4 text-right font-mono text-xs tabular-nums">
                  {if row.pr && row.pr.additions,
                    do: "+#{row.pr.additions} / -#{row.pr.deletions}",
                    else: "–"}
                </td>
                <td class="py-2.5 pr-4 text-right font-mono text-xs tabular-nums">
                  {if row.cost, do: usd(row.cost), else: "–"}
                </td>
                <td class="py-2.5 text-right font-mono text-xs tabular-nums">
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
      </section>
    </Layouts.app>
    """
  end

  attr :pr, :any, required: true

  defp state(assigns) do
    ~H"""
    <span class={[
      "rounded-md px-1.5 py-0.5 font-mono text-[10px] uppercase tracking-wider",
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

  defp sync_errors([]), do: ""
  defp sync_errors([{_url, :no_token} | _]), do: "No GitHub token. Set GEARED_GITHUB_TOKEN."
  defp sync_errors(errors), do: "#{length(errors)} pull requests could not be read."
end
