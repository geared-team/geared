defmodule GearedWeb.DeliveryLive do
  @moduledoc """
  Shows how agent sessions turn into commits, pull requests, merges, direct
  pushes and production deployments.
  """

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"all", "All time", nil}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    authorize(socket, params, :team, &(&1 |> assign(range: range) |> load()))
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()
    since = if days, do: DateTime.add(now, -days * 86_400), else: ~U[1970-01-01 00:00:00Z]
    filters = Map.merge(socket.assigns.access, %{since: since, until: now})
    d = Analytics.delivery(filters)

    assign(socket,
      d: d,
      top: d.funnel |> hd() |> Map.fetch!(:sessions),
      withheld: Geared.Analytics.Privacy.withheld?(filters)
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)
  def render(%{withheld: true} = assigns), do: Layouts.withheld(assigns, "/delivery")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Delivery">
        From session to merge
        <:subtitle>
          How agent sessions turn into commits, pull requests, merges and production deployments. Sessions and cost come from OpenTelemetry, commits and repositories from the agent hook, and pull request states and deployments from GitHub.
        </:subtitle>
      </.page_header>

      <div>
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/delivery?#{%{range: key}}"}
          >
            {label}
          </.pill>
        </.pill_group>
      </div>

      <section
        :if={@d.coverage.otel_sessions > @d.coverage.with_hook}
        id="coverage-warning"
        class="rounded-2xl border border-warning/40 bg-warning/10 p-4 text-sm"
      >
        <.icon name="hero-exclamation-triangle" class="mr-1 size-4 text-warning" />
        {@d.coverage.otel_sessions - @d.coverage.with_hook} of {@d.coverage.otel_sessions} Claude Code sessions that made a commit sent no hook call. Those commits are missing below. Install the hook from the
        <.link navigate={~p"/setup"} class="underline">setup page</.link>
        on every machine.
      </section>

      <div class="grid gap-3 lg:grid-cols-3">
        <.card id="funnel" title="Sessions that delivered" class="lg:col-span-2">
          <div class="space-y-3">
            <div :for={stage <- @d.funnel}>
              <div class="mb-1 flex items-baseline justify-between gap-3 text-sm">
                <span>{stage.label}</span>
                <span class="text-xs tabular-nums">
                  {stage.sessions}
                  <span class="text-muted-foreground">
                    · {share_label(stage.sessions, @top)} · {if stage.cost,
                      do: usd(stage.cost),
                      else: "–"}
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
          <p class="mt-4 text-xs text-muted-foreground">
            Cost is the cost of the sessions in each step. Codex cost is estimated from tokens and list prices.
          </p>
        </.card>

        <.card id="coverage" title="Hook coverage">
          <div class="text-5xl font-bold leading-none tracking-tight">
            {share_label(@d.coverage.with_hook, @d.coverage.otel_sessions)}
          </div>
          <p class="mt-3 text-sm text-muted-foreground">
            {@d.coverage.with_hook} of {@d.coverage.otel_sessions} Claude Code sessions with a commit in OpenTelemetry also sent the commit through the hook. Codex sends no commit count, so it is not in this number.
          </p>
        </.card>
      </div>

      <section id="lead-times" class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <.stat
          id="lead-first-commit"
          label="Session start to first commit"
          value={hours(@d.lead_times.to_first_commit)}
          hint="median"
        />
        <.stat
          id="lead-commit-pr"
          label="First commit to pull request"
          value={hours(@d.lead_times.commit_to_pr)}
          hint="median, for pull requests with an agent commit"
        />
        <.stat
          id="lead-pr-merge"
          label="Pull request to merge"
          value={hours(@d.lead_times.pr_to_merge)}
          hint="median"
        />
        <.stat
          id="lead-production"
          label="First commit to production"
          value={hours(@d.lead_times.to_production)}
          hint="median, for deliveries in repositories with production deployments"
        />
      </section>

      <.card id="production" title="Deliveries and production">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Repository</.th>
                <.th numeric>Deliveries</.th>
                <.th numeric>Without a pull request</.th>
                <.th numeric>Reached production</.th>
                <.th numeric>Escaped</.th>
                <.th>Escape rule</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={r <- @d.production}
                id={"production-#{String.replace(r.repo, ~r/[^\w-]/, "-")}"}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4">{r.repo}</td>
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
          <.empty :if={@d.production == []}>
            No merged pull request or direct push from these sessions.
          </.empty>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          A delivery is a merged agent pull request, or an agent commit that reached the default branch without a pull request. Production comes from GitHub deployments to the environments in GEARED_PRODUCTION_ENVIRONMENTS (default: production). A repository without them shows no production numbers.
        </p>
      </.card>

      <.card id="by-agent" title="By agent">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Agent</.th>
                <.th numeric>Sessions</.th>
                <.th numeric>With a commit</.th>
                <.th numeric>Pull requests</.th>
                <.th numeric>Merge rate</.th>
                <.th numeric>Cost, USD</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={a <- @d.agents} class="border-t border-border">
                <td class="py-2.5 pr-4 text-sm">{agent_label(a.agent)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{a.sessions}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {a.committed}
                  <span class="text-muted-foreground">({share_label(a.committed, a.sessions)})</span>
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{a.prs}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{percent(a.merge_rate)}</td>
                <td class="py-2.5 text-right tabular-nums">
                  {if a.cost, do: usd(a.cost), else: "–"}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@d.agents == []} />
        </div>
      </.card>

      <.card id="by-repo" title="By repository">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Repository</.th>
                <.th numeric>Sessions</.th>
                <.th numeric>Commits</.th>
                <.th numeric>Pull requests</.th>
                <.th numeric>Merged</.th>
                <.th numeric>Merge rate</.th>
                <.th numeric>Cost, USD</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={r <- @d.repos} class="border-t border-border">
                <td class="py-2.5 pr-4">{r.repo}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{r.sessions}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{r.commits}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{r.prs}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{r.merged}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{percent(r.merge_rate)}</td>
                <td class="py-2.5 text-right tabular-nums">
                  {if r.cost, do: usd(r.cost), else: "–"}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@d.repos == []}>
            No commits from the hook in this range. Only repositories with a GitHub remote show here.
          </.empty>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          The cost of a session is split evenly across the repositories that it worked in.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp percent(nil), do: "–"
  defp percent(rate), do: "#{round(rate * 100)}%"

  defp hours(nil), do: "–"
  defp hours(h) when h < 1, do: "#{round(h * 60)} min"
  defp hours(h) when h < 48, do: "#{Float.round(h * 1.0, 1)} h"
  defp hours(h), do: "#{Float.round(h / 24, 1)} d"
end
