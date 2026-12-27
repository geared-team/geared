defmodule GearedCloud.OnboardingLive do
  use GearedWeb, :live_view
  alias Geared.{Activity, Integrations, Operations, Outcomes, Tenant}
  alias GearedCloud.{GitHubInstallations, IngestQuota, Onboarding, SyncHealth}

  @impl true
  def mount(_, _, socket) do
    if Tenant.id() && socket.assigns.current_scope.role == "admin" do
      if connected?(socket) do
        schedule_quota_refresh()
        SyncHealth.subscribe()
        Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
      end

      {:ok,
       socket
       |> stream(:repos, [])
       |> assign(retry: nil, seen: Activity.last_seen(), quota: IngestQuota.current())
       |> progress()
       |> repositories(1)}
    else
      {:ok, redirect(socket, to: ~p"/setup")}
    end
  end

  defp schedule_quota_refresh, do: Process.send_after(self(), :refresh_quota, 5_000)

  defp progress(socket) do
    assign(socket,
      sync: SyncHealth.current(),
      link: Onboarding.linked_request(),
      configured?: Integrations.github_configured?()
    )
  end

  defp repositories(socket, page) do
    app = GitHubInstallations.current()

    socket =
      socket
      |> stream(:repos, [], reset: true)
      |> assign(app: app, page: page, total: nil, failed?: false)

    if app do
      start_async(
        socket,
        :repositories,
        fn -> Onboarding.repositories(app, page) end
      )
    else
      socket
    end
  end

  @impl true
  def handle_async(:repositories, {:ok, {:ok, rows, total}}, socket) do
    if socket.assigns.app == GitHubInstallations.current() do
      {:noreply, socket |> stream(:repos, rows, reset: true) |> assign(total: total)}
    else
      {:noreply, repositories(socket, 1)}
    end
  end

  def handle_async(:repositories, _, socket), do: {:noreply, assign(socket, failed?: true)}

  def handle_async(:retry_sync, result, socket) do
    socket = if result == {:ok, :disconnected}, do: repositories(socket, 1), else: socket
    socket = progress(socket)

    retry =
      case result do
        {:ok, :busy} -> :busy
        {:ok, :disconnected} -> :disconnected
        {:ok, %{errors: _}} -> socket.assigns.sync.outcome
        {:exit, _} -> :failed
      end

    {:noreply, assign(socket, retry: retry)}
  end

  @impl true
  def handle_info(:refresh_quota, socket) do
    schedule_quota_refresh()
    {:noreply, assign(socket, quota: IngestQuota.current())}
  end

  def handle_info(:github_sync_updated, socket) do
    socket = if socket.assigns.retry == :running, do: socket, else: assign(socket, retry: nil)
    {:noreply, progress(socket)}
  end

  def handle_info({:ingested, _}, socket),
    do: {:noreply, assign(socket, seen: Activity.last_seen())}

  @impl true
  def handle_event(
        "retry_sync",
        _,
        %{assigns: %{current_scope: %{role: "admin"}, retry: retry, configured?: true}} = socket
      )
      when retry != :running do
    if Tenant.id() do
      task =
        Tenant.wrap(fn ->
          if Integrations.github_configured?() do
            Operations.exclusive(Outcomes.Scheduler, &Outcomes.sync/0)
          else
            :disconnected
          end
        end)

      {:noreply, socket |> assign(retry: :running) |> start_async(:retry_sync, task)}
    else
      {:noreply, redirect(socket, to: ~p"/setup")}
    end
  end

  def handle_event("refresh", _, socket),
    do:
      {:noreply,
       socket
       |> assign(quota: IngestQuota.current(), seen: Activity.last_seen())
       |> progress()
       |> repositories(1)}

  def handle_event("next", _, %{assigns: %{total: total, page: page}} = socket)
      when is_integer(total) and page * 20 < total,
      do: {:noreply, repositories(socket, page + 1)}

  def handle_event("previous", _, %{assigns: %{page: page}} = socket) when page > 1,
    do: {:noreply, repositories(socket, page - 1)}

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/setup"}>
      <.page_header>
        Setup
        <:actions>
          <.button variant="outline" id="refresh-organization" phx-click="refresh">Refresh</.button>
        </:actions>
      </.page_header>
      <nav id="setup-tabs" aria-label="Setup">
        <.pill_group>
          <.link href={~p"/setup"} class={pill_class()}>This laptop</.link>
          <.link href={~p"/setup/more"} class={pill_class()}>Other agents and by hand</.link>
          <.link href={~p"/setup/organization"} aria-current="page" class={pill_class()}>Organization</.link>
        </.pill_group>
      </nav>
      <.card
        id="organization-telemetry"
        title="Set up OpenTelemetry for your organization"
        class="mt-6"
      >
        <p class="max-w-3xl text-sm">
          Send logs and metrics from supported agents without installing Geared on each laptop. Hooks need the Geared client.
        </p>
        <ol class="mt-3 list-decimal space-y-2 pl-5 text-sm">
          <li>
            Create an <.link href={~p"/admin/rollout#tokens"} class="underline">organization or team token</.link>. Keep the tab open. Members can read shared settings, so never use a personal token.
          </li>
          <li>
            Use the settings for each agent in <.link
              href={~p"/admin/rollout#rollout"}
              class="underline"
            >Rollout</.link>. Merge them with existing settings.
          </li>
          <li>Restart each agent on a test computer. Send a prompt and check the times below.</li>
        </ol>
        <div class="mt-4 grid gap-4 sm:grid-cols-2">
          <div
            :for={
              {agent, name, path} <- [
                {"claude_code", "Claude Code",
                 "Organization settings → Claude Code → Managed settings → env"},
                {"codex", "Codex",
                 "Admin Console → Agent security → Edit as TOML → Global requirements.toml → [otel]"}
              ]
            }
            class="border-t border-border pt-3 text-sm"
          >
            <h3 class="font-semibold">{name}</h3>
            <p class="mt-1 text-muted-foreground">{path}</p>
            <p id={"otel-#{agent}"} class="mt-2">
              Latest OpenTelemetry event: {if at = @seen[{agent, "otel"}],
                do: ago(at),
                else: "None yet"}
            </p>
          </div>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          These times include all computers. One event confirms that one client connected. If your plan does not support central settings, use <.link
            href={~p"/admin/rollout#managed-devices"}
            class="underline"
          >device management</.link>.
        </p>
      </.card>
      <div class="mt-6 grid items-start gap-6 lg:grid-cols-2">
        <.card id="organization-progress" title={@current_scope.organization_name}>
          <dl class="divide-y divide-border text-sm">
            <div class="pb-4">
              <dt class="font-semibold">Agent activity</dt>
              <dd class="mt-1">
                {if @seen != %{}, do: "Received events", else: "Waiting for the first event"}
              </dd>
              <.link href={~p"/setup"} class="underline">Set up a laptop</.link>
            </div>
            <div class="py-4">
              <dt class="font-semibold">Ingestion on this server</dt>
              <dd id="organization-ingest" class="mt-1">
                <p>
                  This minute, the server counted {@quota.requests} of {@quota.limit} requests across all tokens. The count includes requests that exceeded the organization limit.
                </p>
                <div
                  :if={@quota.rejected > 0 or @quota.requests >= @quota.limit}
                  id="organization-ingest-alert"
                  role="alert"
                  class="mt-2 rounded-lg border border-amber-500/40 bg-amber-500/10 p-3"
                >
                  <p :if={@quota.rejected > 0}>
                    During this minute and the previous minute, the server returned HTTP 429 for {@quota.rejected} {if @quota.rejected ==
                                                                                                                         1,
                                                                                                                       do:
                                                                                                                         "request",
                                                                                                                       else:
                                                                                                                         "requests"} over the organization limit.
                    Wait the number of seconds in the Retry-After header before you retry.
                  </p>
                  <p :if={@quota.requests >= @quota.limit}>The organization has reached its limit.</p>
                  Spread requests over time or ask a Cloud manager to raise the limit.
                </div>
              </dd>
            </div>
            <div class="py-4">
              <dt class="font-semibold">GitHub sync</dt>
              <dd id="organization-sync" class="mt-1">
                <p :if={@sync.outcome == :never}>No sync recorded yet.</p>
                <div
                  :if={@sync.outcome in [:partial, :failed]}
                  id="organization-sync-alert"
                  role="alert"
                >
                  {if @sync.outcome == :failed,
                    do: "The last sync failed.",
                    else: "The last sync was incomplete."}
                  <.link href={~p"/settings/integrations"} class="underline">Check the GitHub connection</.link>
                  and verify repository access before the next sync.
                </div>
                <p :if={@sync.last_success_at}>
                  Last successful sync {Calendar.strftime(@sync.last_success_at, "%Y-%m-%d %H:%M UTC")}
                </p>
                <.button
                  :if={@configured? or @retry == :running}
                  id="retry-github-sync"
                  variant="outline"
                  phx-click="retry_sync"
                  disabled={@retry == :running}
                >
                  {if @retry == :running, do: "Syncing…", else: "Retry GitHub sync"}
                </.button>
                <p :if={@retry} id="github-sync-result" role="status">
                  <%= case @retry do %>
                    <% :running -> %>
                      The GitHub sync is in progress.
                    <% :busy -> %>
                      Another GitHub sync is in progress. Wait for it to finish.
                    <% :success -> %>
                      The GitHub sync completed successfully.
                    <% :partial -> %>
                      The sync was incomplete. Check repository access. Retry the sync.
                    <% :failed -> %>
                      The sync failed. Check the GitHub connection. Retry the sync.
                    <% :disconnected -> %>
                      Connect GitHub before you retry.
                  <% end %>
                </p>
              </dd>
              <.link href={~p"/data-health"} class="underline">Check data health</.link>
            </div>
            <div class="pt-4">
              <dt class="font-semibold">Session linked to a pull request</dt>
              <dd :if={@link} class="mt-1 break-words">
                <.link id="linked-session" href={~p"/sessions/#{@link.session}"} class="underline">View session for {@link.repo}#{@link.number}</.link>
              </dd>
              <dd :if={!@link} class="mt-1">
                No linked PR yet. Open a pull request with an agent and wait for the next sync.
              </dd>
            </div>
          </dl>
        </.card>
        <.card id="organization-repositories" title="GitHub repositories">
          <.link id="manage-installation" href={~p"/settings/integrations"} class="text-sm underline">{if @app,
            do: "Manage GitHub connection",
            else: "Connect the GitHub App"}</.link>
          <div :if={@app} class="mt-4 text-sm">
            <p class="font-semibold">{@app.account}</p>
            <.link
              id="repair-repository-access"
              href={"https://github.com/settings/installations/#{@app.installation_id}"}
              class="underline"
            >Edit repository access on GitHub</.link>
            <p :if={@failed?} role="alert">
              Could not read repository access. Check the GitHub installation and refresh.
            </p>
            <p :if={is_nil(@total) and !@failed?} role="status">Checking access…</p>
            <p :if={@total == 0}>The app cannot access any repositories.</p>
            <p :if={is_integer(@total) and @total > 0}>
              Showing {(@page - 1) * 20 + 1}–{min(@page * 20, @total)} of {@total}
            </p>
            <ul id="available-repositories" phx-update="stream" class="mt-3 divide-y divide-border">
              <li :for={{id, repo} <- @streams.repos} id={id} class="break-all py-2">{repo.name}</li>
            </ul>
            <div :if={is_integer(@total) and @total > 20} class="mt-3 flex gap-2">
              <.button
                id="previous-repos"
                phx-click="previous"
                variant="outline"
                disabled={@page == 1}
              >Previous</.button>
              <.button
                id="next-repos"
                phx-click="next"
                variant="outline"
                disabled={@page * 20 >= @total}
              >Next</.button>
            </div>
          </div>
        </.card>
      </div>
    </Layouts.app>
    """
  end
end
