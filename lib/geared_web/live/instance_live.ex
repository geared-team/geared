defmodule GearedWeb.InstanceLive do
  use GearedWeb, :live_view
  alias Geared.{Instance, Operations}
  alias Geared.Operations.OffsiteBackup
  alias Geared.Operations.{Backups, History, Updates}

  @community not Application.compile_env(:geared, :cloud)
  @sections [
    general: {"Overview", "/settings/instance"},
    storage: {"Storage", "/settings/instance/storage"},
    backups: {"Backups", "/settings/instance/backups"},
    updates: {"Updates", "/settings/instance/updates"},
    network: {"Network", "/settings/instance/network"},
    about: {"About", "/settings/instance/about"}
  ]

  @next_setup if Application.compile_env(:geared, :cloud),
                do: "/setup",
                else: "/settings/integrations?setup=1"

  @impl true
  def mount(params, _session, socket) do
    if socket.assigns.current_scope.user do
      action = socket.assigns.live_action

      show_sections =
        @community and Keyword.has_key?(@sections, action) and
          not (action == :general and params["setup"] == "1")

      {:ok,
       socket
       |> assign(sections: if(show_sections, do: @sections, else: []))
       |> load(action, params)}
    else
      {:ok, redirect(socket, to: ~p"/")}
    end
  end

  defp load(socket, :general, params) do
    row = Instance.setting()
    managed = Instance.overrides()
    values = for {key, value} <- managed, into: %{}, do: {key, value || Map.fetch!(row, key)}

    values =
      if @community and params["setup"] == "1" and is_nil(values.base_url),
        do: %{values | base_url: GearedWeb.Endpoint.url()},
        else: values

    assign(socket,
      newer: if(socket.assigns.sections != [], do: Updates.available()),
      overview: if(socket.assigns.sections != [], do: Operations.overview()),
      setup: params["setup"] == "1",
      require_url: @community and params["setup"] == "1",
      initial_retention: params["setup"] == "1" and is_nil(Geared.Retention.setting().id),
      managed: managed,
      form: to_form(Instance.change(struct(row, values), %{}), as: :instance),
      default_url: GearedWeb.Endpoint.url()
    )
  end

  defp load(socket, :updates, _), do: assign(socket, update: nil)

  defp load(socket, :storage, _), do: assign(socket, report: Operations.Storage.report())

  defp load(socket, :network, _), do: assign(socket, connections: Operations.connections())

  defp load(socket, :about, _) do
    groups = GearedWeb.DistributionController.available()

    socket
    |> assign(version: Updates.current(), no_downloads: groups == [])
    |> stream(:distribution, groups)
  end

  defp load(socket, :backups, _) do
    dir = Backups.directory()
    rows = Backups.history(dir)
    files = if is_list(rows), do: rows, else: []
    latest = List.first(files)
    %{offsite: offsite, restored: restored} = Backups.external_reports()

    socket
    |> assign(
      cron_form: to_form(OffsiteBackup.defaults(), as: :cron),
      cron: nil,
      count: length(files),
      unavailable: rows == :unavailable,
      offsite: offsite,
      restored: restored,
      late: latest != nil and DateTime.diff(DateTime.utc_now(), latest.time, :hour) >= 24
    )
    |> stream_configure(:archives,
      dom_id: fn row -> "backup-" <> Base.url_encode64(row.name, padding: false) end
    )
    |> stream(:archives, Enum.take(files, 30))
  end

  defp load(socket, :system, _) do
    stats = Operations.status()
    runs = History.recent(10)

    socket
    |> assign(stats: stats, days_left: History.days_left(stats.disk), no_runs: runs == [])
    |> stream(:queues, Operations.cli_queues())
    |> stream(:runs, runs)
  end

  defp load(socket, :audit, _) do
    entries = Instance.recent()
    socket |> assign(empty: entries == []) |> stream(:entries, entries)
  end

  @impl true
  def handle_event(event, %{"cron" => attrs}, %{assigns: %{live_action: :backups}} = socket)
      when event in ["edit-cron", "generate-cron"] and is_map(attrs) do
    params = OffsiteBackup.params(attrs)

    {cron, errors} =
      case OffsiteBackup.generate(params) do
        {:ok, entry} -> {if(event == "generate-cron", do: entry), []}
        {:error, errors} -> {nil, errors}
      end

    form = to_form(params, as: :cron, errors: errors)
    {:noreply, assign(socket, cron_form: form, cron: cron)}
  end

  def handle_event("check-updates", _, %{assigns: %{live_action: :updates}} = socket) do
    {:noreply, assign(socket, update: Updates.check())}
  end

  def handle_event("save", %{"instance" => attrs}, %{assigns: %{live_action: :general}} = socket) do
    attrs = if socket.assigns.initial_retention, do: attrs, else: Map.delete(attrs, "raw_days")

    case Instance.save(socket.assigns.current_scope.user, attrs) do
      {:ok, _} when socket.assigns.setup ->
        {:noreply, push_navigate(socket, to: @next_setup)}

      {:ok, _} ->
        {:noreply, socket |> load(:general, %{}) |> put_flash(:info, "Saved instance settings.")}

      {:error, :forbidden} ->
        {:noreply, redirect(socket, to: ~p"/")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :instance, action: :validate))}
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :community, @community)

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/settings"}>
      <.page_header>
        Settings
        <:line>
          {Map.get(%{system: "System health", audit: "Audit log"}, @live_action, "Instance")}
        </:line>
      </.page_header>
      <Layouts.settings_tabs active={if @sections == [], do: @live_action, else: :general} />
      <p
        :if={@community and @live_action == :general and @setup}
        class="text-sm text-muted-foreground"
      >
        To preview reports before you connect an agent, <.link
          id="preview-demo"
          navigate={~p"/setup#setup-demo"}
          class="font-medium text-accent-ink underline"
        >explore sample data in Setup</.link>.
      </p>
      <nav
        :if={@sections != []}
        aria-label="Instance"
        id="instance-nav"
        class="flex flex-wrap gap-x-3 gap-y-2 text-xs sm:gap-x-5 sm:text-sm"
      >
        <.link
          :for={{action, {title, path}} <- @sections}
          navigate={path}
          aria-current={action == @live_action && "page"}
          class="border-b-2 border-transparent py-1 text-muted-foreground hover:text-foreground aria-[current=page]:border-accent-ink aria-[current=page]:font-semibold aria-[current=page]:text-foreground"
        >{title}</.link>
      </nav>
      <GearedWeb.InstanceUpdates.updates :if={@live_action == :updates} update={@update} />
      <GearedWeb.InstanceStorage.storage :if={@live_action == :storage} report={@report} />
      <.card :if={@live_action == :about} id="instance-about" title="About Geared Community">
        <p class="text-sm">Server version <strong id="about-version">{@version}</strong></p>
        <p :if={@no_downloads} id="about-empty" class="mt-4 text-sm text-muted-foreground">
          This build includes no downloadable inventories or license files.
        </p>
        <dl id="distribution" phx-update="stream" class="mt-4 divide-y divide-border text-sm">
          <div
            :for={{id, group} <- @streams.distribution}
            id={id}
            class="flex flex-wrap items-baseline justify-between gap-2 py-3"
          >
            <dt class="font-medium">{group.name}</dt>
            <dd class="flex flex-wrap gap-x-4 gap-y-2">
              <a
                :for={{file, label} <- group.files}
                id={"download-#{String.replace(file, ".", "-")}"}
                href={"/settings/instance/about/#{file}"}
                download
                aria-label={"#{group.name} · #{label}"}
                class="text-accent-ink underline underline-offset-4 hover:text-foreground"
              >{label}</a>
            </dd>
          </div>
        </dl>
        <p class="mt-4 text-sm text-muted-foreground">
          The full container image software bill of materials (SBOM) is available only in GitHub Releases.
          This page reads local files and does not contact GitHub.
        </p>
      </.card>
      <.card :if={@live_action == :network} id="instance-network" title="Outbound connections">
        <p class="text-sm text-muted-foreground">
          These settings show which services Geared can contact. They do not record network traffic.
        </p>
        <.readings rows={[
          {"GitHub · Pull requests", configuration(@connections.github)},
          {"SMTP · Email", configuration(@connections.smtp)},
          {"Slack · Digests and budgets",
           if(@connections.slack, do: "Configured", else: "Not configured")},
          {"GitHub · Release checks",
           if(Updates.approved() == "", do: "Only on request", else: "Offline")},
          {"OpenID Connect · Sign-in",
           if(Geared.OIDC.config(), do: "Configured", else: "Not configured")},
          {"Geared Cloud · Product analytics", "Off in Community"}
        ]} />
        <p class="mt-4 text-sm text-muted-foreground">
          Agents contact their own providers. The reverse proxy and backup jobs run separately.
        </p>
        <.link navigate={~p"/settings/integrations"} class="mt-3 inline-block text-sm underline">Manage integrations</.link>
      </.card>
      <div :if={@live_action == :backups} class="space-y-6">
        <.card id="backup-state" title="Recovery status">
          <.readings rows={[
            {"Local archives", if(@unavailable, do: "Cannot read the directory", else: @count)},
            {"Last off-site copy", timestamp(@offsite)},
            {"Last isolated restore test", timestamp(@restored)}
          ]} />
          <p :if={@late} class="mt-3 text-sm font-medium text-destructive">
            The latest local archive is at least 24 hours old.
          </p>
          <p class="mt-3 text-sm text-muted-foreground">
            An integrity check reads the dump. Only a restore test loads it into another database. External jobs must supply their own reports.
          </p>
        </.card>
        <.card id="offsite-backup" title="Schedule encrypted off-site backups">
          <p class="text-sm text-muted-foreground">
            Create a daily cron entry for the Linux backup host. Geared does not save these settings or run the job.
            Enter local paths only. Keep credentials and private keys off this form.
          </p>
          <.form
            for={@cron_form}
            id="offsite-form"
            phx-change="edit-cron"
            phx-submit="generate-cron"
            class="mt-4 space-y-3"
          >
            <div class="grid gap-x-4 gap-y-1 sm:grid-cols-2">
              <.input
                field={@cron_form[:source]}
                type="select"
                label="Installation"
                options={[{"Docker Compose", "compose"}, {"Local release", "release"}]}
              />
              <.input field={@cron_form[:time]} type="time" label="Daily time on the host" required />
              <.input
                field={@cron_form[:directory]}
                label={
                  if @cron_form[:source].value == "compose",
                    do: "Compose project directory",
                    else: "Release directory"
                }
                required
              />
              <.input field={@cron_form[:script]} label="Backup script" required />
              <.input field={@cron_form[:mount]} label="Off-site mount point" required />
              <.input field={@cron_form[:destination]} label="Directory under the mount" required />
              <.input field={@cron_form[:recipients]} label="Public age recipients file" required />
            </div>
            <p class="text-xs text-muted-foreground">
              Use absolute paths with letters, numbers, slashes, dots, underscores and hyphens.
            </p>
            <.button type="submit" id="generate-cron" variant="primary">Generate cron entry</.button>
          </.form>
          <div :if={@cron} id="offsite-result" class="mt-4 space-y-3 text-sm" aria-live="polite">
            <pre class="whitespace-pre-wrap break-all rounded-lg bg-muted p-3"><code>{@cron}</code></pre>
            <a
              id="download-cron"
              href={"data:text/plain;base64," <> Base.encode64(@cron)}
              download="geared-offsite.cron"
              class="font-medium text-accent-ink underline"
            >Download cron entry</a>
            <ol class="list-decimal space-y-2 pl-5">
              <li>
                Install
                <a
                  id="offsite-script"
                  href="https://raw.githubusercontent.com/geared-team/geared/v0.1.0/scripts/offsite-backup.sh"
                  class="underline"
                  target="_blank"
                  rel="noreferrer"
                >offsite-backup.sh</a>
                at <code class="break-all">{@cron_form[:script].value}</code>.
                Check the SHA-256 checksum before you make it executable.
                <code class="block break-all text-xs">27128768df8c9510a6f700fb9491aa67c95717ac9c0edefb10cb2fca890afc11</code>
              </li>
              <li>
                Follow the
                <a
                  href="https://github.com/geared-team/geared/blob/v0.1.0/docs/offsite-backups.md"
                  class="underline"
                  target="_blank"
                  rel="noreferrer"
                >backup guide</a>
                to prepare storage and keys. Test the command without the first five schedule fields. Verify a restore.
              </li>
              <li>
                Run <code>crontab -e</code>
                as the backup user on the host. Append the downloaded line and save it.
              </li>
            </ol>
          </div>
        </.card>
        <.card id="backup-files" title="Latest local backups">
          <p :if={@count == 0} class="text-sm">No local archives to show.</p>
          <p :if={@count > 30} class="text-sm">Showing the 30 most recent files.</p>
          <div id="backup-history" phx-update="stream" class="divide-y divide-border text-sm">
            <div
              :for={{id, file} <- @streams.archives}
              id={id}
              class="flex flex-wrap justify-between gap-2 py-3"
            >
              <div>
                <span class="break-all font-medium">{file.name}</span><p class="text-muted-foreground">
                  {timestamp(file.time)} · {size_label(file.bytes)}<span :if={file.duration}> · {file.duration} ms</span>
                </p>
              </div>
              <span>{if file.verified,
                do: "Verified " <> timestamp(DateTime.from_unix!(file.verified)),
                else: "No verification recorded"}</span>
            </div>
          </div>
        </.card>
        <.card id="backup-commands" title="Back up and verify">
          <div class="space-y-3 text-sm">
            <p>
              Run these commands on the Compose host. Replace the example filename with the new archive name.
            </p>
            <code class="block break-all rounded-lg bg-muted p-3">docker compose exec geared bin/geared-server backup</code>
            <code class="block break-all rounded-lg bg-muted p-3">docker compose exec geared bin/geared-server backup verify geared-EXAMPLE.tar.gz</code>
            <p>
              Store an encrypted copy off site. Test recovery on an isolated host with an empty database and the same release.
            </p>
            <a href="https://geared.team/docs/operations#backups" class="underline" rel="noreferrer">Read the recovery instructions</a>
          </div>
        </.card>
      </div>
      <.card
        :if={@live_action == :general && @overview}
        id="instance-overview"
        title="Server overview"
      >
        <p :if={@newer} id="available-update" class="mb-3 text-sm">
          Geared {@newer} is available. <GearedWeb.InstanceUpdates.changelog tag={@newer} />
          <.link navigate={elem(@sections[:updates], 1)} class="ml-2 text-accent-ink underline">Upgrade steps</.link>
        </p>
        <.readings rows={[
          {"Geared", @overview.app_version},
          {"Approved version",
           if(Updates.approved() == "", do: "Not set", else: available(@overview))},
          {"PostgreSQL", @overview.postgres},
          {"Database size", size_label(@overview.db_size_bytes)},
          {"Application disk", disk(@overview.disk)},
          {"CLI installations", installations(@overview.devices)},
          {"Raw data retention",
           if(@overview.retention, do: "#{@overview.retention} days", else: "Keep all")},
          {"Latest local backup", backup(@overview.last_backup)}
        ]} />
      </.card>
      <div
        :if={@live_action == :general}
        class="grid items-start gap-6 xl:grid-cols-[minmax(0,3fr)_minmax(16rem,2fr)]"
      >
        <.card id="instance" title={if @setup, do: "Set up your workspace", else: "Workspace"}>
          <.form for={@form} id="instance-form" phx-submit="save" class="space-y-4">
            <input type="hidden" name="instance[submitted]" value="1" />
            <div :for={
              {key, label, hint, env} <- [
                {:name, "Workspace name", "Your team", "GEARED_INSTANCE_NAME"},
                {:base_url, "Application URL", @default_url, "PHX_HOST"},
                {:ingest_url, "Ingestion URL", "Use the application URL", "GEARED_INGEST_URL"},
                {:timezone, "Time zone", "Etc/UTC", "GEARED_TIMEZONE"}
              ]
            }>
              <.input
                field={@form[key]}
                label={label}
                type={if key in [:base_url, :ingest_url], do: "url", else: "text"}
                disabled={!!@managed[key]}
                required={@require_url and key == :base_url and !@managed[key]}
                placeholder={hint}
                maxlength="255"
              />
              <p :if={@managed[key]} class="text-xs text-muted-foreground">Managed by {env}</p>
            </div>
            <p class="text-sm text-muted-foreground">
              The application URL sets the address in login links. Agents use the same address unless you set an ingestion URL.
              If you change the destination, update existing agents too.
            </p>
            <div :if={@initial_retention}>
              <.input
                field={@form[:raw_days]}
                type="number"
                min="32"
                step="1"
                label="Raw data retention (days)"
                placeholder="Keep all raw data"
              />
              <p class="text-sm text-muted-foreground">
                Leave blank to keep all data. A limit permanently deletes older events, metrics, device records and payloads each hour. Summaries and pull request links remain.
              </p>
            </div>
            <.button id="instance-save" variant="primary" type="submit" phx-disable-with="Saving…">
              {if @setup, do: "Save and continue", else: "Save changes"}
            </.button>
          </.form>
        </.card>
        <.card id="instance-access" title="Access and data">
          <div class="divide-y divide-border text-sm">
            <.link
              :for={
                {label, path} <- [
                  {"People and roles", ~p"/admin"},
                  {"Ingestion tokens", ~p"/admin/rollout"},
                  {"Login email and GitHub", ~p"/settings/integrations"},
                  {"Data retention", ~p"/settings#retention"},
                  {"Connect a laptop", ~p"/setup"}
                ]
              }
              navigate={path}
              class="flex items-center justify-between gap-2 py-3 hover:text-accent-ink"
            >
              {label}<.icon name="hero-chevron-right-micro" class="size-4" />
            </.link>
          </div>
        </.card>
      </div>
      <div :if={@live_action == :system} class="grid items-start gap-6 lg:grid-cols-2">
        <.card id="system-health" title="Server">
          <.readings rows={[
            {"Running Geared version", @stats.app_version},
            {"Available Geared version", available(@stats)},
            {"Bundled CLI", @stats.cli_version || "Not bundled"},
            {"PostgreSQL", size_label(@stats.db_size_bytes)},
            {"Database TLS", database_tls(@stats.database_security)},
            {"Database role", database_role(@stats.database_security)},
            {"Data disk", disk(@stats.disk)},
            {"Estimated time until disk is full",
             if(is_integer(@days_left),
               do: "#{@days_left} days at recent usage",
               else: "Needs at least 24 hours of growth"
             )},
            {"Last backup file", backup(@stats.last_backup)},
            {"TLS certificate dates", certificate(@stats.certificate)},
            {"Runtime memory", size_label(@stats.vm.memory_bytes)},
            {"Uptime", "#{div(@stats.vm.uptime_seconds, 60)} min"}
          ]} />
        </.card>
        <.card id="system-ingest" title="Ingestion and analytics">
          <.readings rows={[
            {"Active ingestion tokens", @stats.active_tokens},
            {"Last OpenTelemetry payload", timestamp(@stats.last_payload_at)},
            {"Last hook with device data", timestamp(@stats.last_hook_device_at)},
            {"Analytics", if(@stats.rollups.pending?, do: "Pending", else: "Up to date")},
            {"Rollup queue",
             "#{@stats.queued_sessions} sessions, #{@stats.queued_changes} hour changes"},
            {"Last rollup refresh", timestamp(@stats.rollups.refreshed_at)},
            {"History backfill", backfill(@stats.rollups.backfill_before)},
            {"CLI installations", installations(@stats.devices)}
          ]} />
          <.link
            class="mt-4 inline-block text-sm underline"
            navigate={~p"/data-health#health-devices"}
          >
            Check agents and device versions
          </.link>
        </.card>
        <.card id="system-integrations" title="Integrations">
          <.readings rows={[
            {"SMTP configuration", configuration(@stats.smtp)},
            {"GitHub token", configuration(@stats.github)},
            {"Scheduled GitHub sync", sync(@stats.scheduled_sync)},
            {"Last pull request update", timestamp(@stats.last_pull_request_at)}
          ]} />
          <.link class="mt-4 inline-block text-sm underline" navigate={~p"/settings/integrations"}>
            Manage integrations
          </.link>
        </.card>
        <.card id="system-queues" title="CLI delivery">
          <p class="text-sm text-muted-foreground">
            Each installation reports its queue for this destination. Run <code>geared status</code>
            on the machine for current counts.
          </p>
          <div id="queue-reports" phx-update="stream" class="divide-y divide-border text-sm">
            <p id="no-queue-reports" class="hidden only:block py-3">No queue reports yet.</p>
            <article :for={{id, row} <- @streams.queues} id={id} class="space-y-1 py-3 wrap-anywhere">
              <h3 class="font-semibold">
                {row.hostname || "Unnamed host"} · {String.slice(row.id, 0, 8)}
              </h3>
              <p class="text-xs text-muted-foreground">Received {timestamp(row.received)}</p>
              <p :if={row.snapshot}>{GearedWeb.DeviceDiagnostics.queue_summary(row.snapshot)}</p>
              <p :if={row.error}>Last reported error {row.error} at {timestamp(row.error_at)}.</p>
            </article>
          </div>
        </.card>
        <.card id="maintenance-runs" title="Recent maintenance">
          <p :if={@no_runs} class="text-sm text-muted-foreground">No runs recorded yet.</p>
          <div id="maintenance-history" phx-update="stream" class="divide-y divide-border">
            <div
              :for={{id, row} <- @streams.runs}
              id={id}
              class="flex flex-wrap justify-between gap-2 py-3 text-sm"
            >
              <span>{Map.get(
                %{"github" => "GitHub sync", "email" => "Login email"},
                row.job,
                String.capitalize(row.job)
              )}</span>
              <span class={
                if row.outcome == "failed", do: "text-destructive", else: "text-muted-foreground"
              }>{String.capitalize(row.outcome)} · {row.duration_ms} ms</span>
              <time class="w-full text-xs text-muted-foreground">{timestamp(row.finished_at)}</time>
            </div>
          </div>
        </.card>
        <.card id="maintenance" title="Maintenance">
          <p class="text-sm text-muted-foreground">Run these commands inside the server container.</p>
          <div
            :for={
              {label, command} <- [
                {"Check the server", "doctor"},
                {"Check configuration", "config validate"},
                {"Check scheduled work", "maintenance status"},
                {"Collect diagnostics", "support-bundle"},
                {"Check for an upgrade", "upgrade check"},
                {"Back up the database and settings", "backup"},
                {"List backups", "backup list"},
                {"Preview retention", "retention preview"},
                {"Update pull requests", "github sync"},
                {"Resume the analytics backfill", "rollups backfill"}
              ]
            }
            class="mt-4"
          >
            <p class="text-sm font-medium">{label}</p>
            <code class="mt-1 block break-words rounded-lg bg-muted p-3 text-xs">bin/geared-server {command}</code>
          </div>
        </.card>
      </div>
      <.card :if={@live_action == :audit} id="audit" title="Last 50 administrative changes">
        <p :if={@empty} class="text-sm text-muted-foreground">No changes recorded yet.</p>
        <div id="audit-entries" phx-update="stream" class="divide-y divide-border">
          <div
            :for={{id, row} <- @streams.entries}
            id={id}
            class="grid gap-1 py-3 text-sm md:grid-cols-3"
          >
            <span class="font-medium">{String.replace(row.action, "_", " ")}</span>
            <span class="break-all">{row.email || "No linked account"}</span>
            <time class="text-muted-foreground md:text-right">{Calendar.strftime(
              row.time,
              "%Y-%m-%d %H:%M UTC"
            )}</time>
          </div>
        </div>
      </.card>
    </Layouts.app>
    """
  end

  defp readings(assigns) do
    ~H"""
    <dl class="divide-y divide-border text-sm">
      <div :for={{label, value} <- @rows} class="flex flex-wrap justify-between gap-2 py-3">
        <dt class="text-muted-foreground">{label}</dt>
        <dd class="break-words font-medium tabular-nums">{value}</dd>
      </div>
    </dl>
    """
  end

  defp available(stats) do
    case Operations.compare_versions(stats.app_version, stats.available_version) do
      :lt -> "#{stats.available_version} (update available)"
      :eq -> "#{stats.available_version} (current)"
      :gt -> "#{stats.available_version} (running a newer version)"
      :unknown -> "Unknown (GEARED_AVAILABLE_VERSION)"
    end
  end

  defp installations(%{total: 0}), do: "None reported"

  defp installations(devices),
    do: "#{devices.total} total, #{devices.outdated} outdated, #{devices.unknown} unknown"

  defp timestamp(nil), do: "None recorded"
  defp timestamp(time), do: Calendar.strftime(time, "%Y-%m-%d %H:%M:%S UTC")

  defp backfill(nil), do: "Complete"
  defp backfill(time), do: "Pending before #{timestamp(time)}"

  defp disk(:unavailable), do: "Unavailable"
  defp disk(data), do: "#{size_label(data.free_bytes)} free of #{size_label(data.total_bytes)}"

  defp backup(:none), do: "No nonempty archives"
  defp backup(:missing), do: "Directory missing"
  defp backup(:unavailable), do: "Directory unavailable"
  defp backup(time), do: "#{timestamp(time)} (#{ago(time)})"

  defp database_tls(:unknown), do: "Unknown"

  defp database_tls(db) do
    client = if db.client_tls, do: "TLS enabled", else: "TLS off"
    "App: #{client} · PostgreSQL: #{db.backend_tls}"
  end

  defp database_role(:unknown), do: "Unknown"
  defp database_role(%{superuser: true}), do: "Superuser"
  defp database_role(%{create_in_public: true}), do: "Can create objects in public"
  defp database_role(_), do: "Cannot create objects in public"

  defp certificate(:unknown), do: "Unknown (GEARED_TLS_CERT_FILE)"
  defp certificate(:unavailable), do: "Cannot read certificate dates"

  defp certificate(cert) do
    label = %{future: "Not yet valid. Expires", expired: "Expired", in_date: "Expires"}
    "#{label[cert.state]} · #{timestamp(cert.expires_at)}"
  end

  defp configuration(:environment), do: "Configured by environment"
  defp configuration(:saved), do: "Saved"
  defp configuration(:unset), do: "Not configured"
  defp configuration(:unreadable), do: "Cannot decrypt settings"

  defp sync(:waiting), do: "No runs since startup"
  defp sync(:disabled), do: "Disabled"
  defp sync(:unavailable), do: "Scheduler unavailable"
  defp sync({at, :failed}), do: "Failed · #{timestamp(at)}"
  defp sync({at, 0}), do: "Succeeded · #{timestamp(at)}"
  defp sync({at, count}), do: "#{count} errors · #{timestamp(at)}"
end
