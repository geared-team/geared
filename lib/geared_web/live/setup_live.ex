defmodule GearedWeb.SetupLive do
  @moduledoc """
  Connects the laptop of the signed-in person on two tabs. This laptop
  (`/setup`): their own ingest token, one command, and the first event.
  More (`/setup/more`): the configuration that keeps telemetry on, the
  client and the hooks by hand, and the other agents. The tabs are one
  LiveView, so the token that the person made or pasted stays in the telemetry settings. The person lists and revokes
  their tokens on the account page (`GearedWeb.AccountLive`). The rollout
  to many laptops (org and team tokens, managed settings, the Cursor team
  export) and the GitHub access are on the Rollout tab of the admin page
  (`/admin/rollout`).
  """

  use GearedWeb, :live_view

  alias Geared.{Accounts, Activity, Integrations}
  alias Geared.Accounts.User
  alias GearedWeb.{AgentConfig, ClientController}

  @community not Application.compile_env(:geared, :cloud)

  @plugin_path Path.expand("../../../priv/opencode/geared.ts", __DIR__)
  @external_resource @plugin_path
  @opencode_plugin File.read!(@plugin_path)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())

    scope = socket.assigns.current_scope
    checklist? = @community and match?(%User{role: "admin"}, scope.user)
    if checklist? and connected?(socket), do: schedule_refresh()

    {:ok,
     socket
     |> assign(
       checklist?: checklist?,
       demo: :idle,
       demo_form: to_form(%{}, as: :demo)
     )
     |> assign(form: to_form(%{"token" => ""}), new_token: nil, own_form: own_form())
     |> assign(opencode_plugin: @opencode_plugin, tokens?: Accounts.ingest_tokens?())
     |> load_own_tokens()
     |> assign(cli_version: Geared.Operations.cli_version())}
  end

  # The address that this browser used to open Geared, unless
  # GEARED_INGEST_URL is set (`ClientController.server_url/1`).
  @impl true
  def handle_params(_params, uri, socket) do
    url = uri |> URI.parse() |> ClientController.server_url()

    cfg = Map.merge(%{token: ""}, socket.assigns[:cfg] || %{})

    {:noreply,
     socket
     |> load_seen()
     |> load_checklist()
     |> assign(
       url: url,
       cfg: Map.merge(cfg, %{url: url, download: ClientController.download_url(URI.parse(uri))})
     )}
  end

  @impl true
  if @community do
    def handle_event("prepare-demo", _, %{assigns: %{checklist?: true, demo: :idle}} = socket) do
      if Accounts.admin?(socket.assigns.current_scope.user) do
        {:noreply,
         socket |> assign(:demo, :loading) |> start_async(:demo, &Geared.Demo.prepare/0)}
      else
        {:noreply, redirect(socket, to: ~p"/")}
      end
    end

    def handle_event("prepare-demo", _, socket), do: {:noreply, socket}
  end

  def handle_event("change", %{"token" => token}, socket) do
    token = token |> String.trim() |> String.replace(~r/[^A-Za-z0-9_-]/, "")

    {:noreply,
     assign(socket, cfg: %{socket.assigns.cfg | token: token}, form: to_form(%{"token" => token}))}
  end

  # A person makes their own token. An install without people makes the
  # token of the org.
  def handle_event("make_token", params, socket) do
    scope = socket.assigns.current_scope

    result =
      case Accounts.create_own_ingest_token(scope, params["own_token"] || %{}) do
        {:error, :no_user} when scope.role == "admin" ->
          Accounts.create_ingest_token(nil, %{name: "setup"})

        result ->
          result
      end

    case result do
      {:ok, token, record} ->
        {:noreply,
         socket
         |> assign(
           new_token: token,
           tokens?: true,
           own_form: own_form("own_token_#{record.id}"),
           cfg: %{socket.assigns.cfg | token: token},
           form: to_form(%{"token" => token})
         )
         |> load_own_tokens()
         |> load_checklist()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, own_form: to_form(changeset, as: :own_token))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "An admin must make the first token.")}
    end
  end

  @impl true
  def handle_async(:demo, {:ok, {:ok, :ready}}, socket),
    do: {:noreply, assign(socket, :demo, :ready)}

  def handle_async(:demo, _, socket) do
    {:noreply,
     socket
     |> assign(:demo, :idle)
     |> put_flash(:error, "Could not prepare the sample data. Try again.")}
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load_seen(socket)}

  def handle_info(:refresh_checklist, socket) do
    schedule_refresh()
    {:noreply, load_checklist(socket)}
  end

  defp schedule_refresh, do: Process.send_after(self(), :refresh_checklist, 30_000)

  defp load_checklist(%{assigns: %{checklist?: true, live_action: :laptop}} = socket) do
    admin = socket.assigns.current_scope.user

    assign(socket,
      url_ready?: !!(Geared.Instance.overrides().base_url || Geared.Instance.setting().base_url),
      backup?:
        match?(
          %DateTime{},
          Geared.Operations.Local.last_backup(Geared.Operations.Backups.directory())
        ) or
          match?(%DateTime{}, Geared.Operations.Backups.external_reports().offsite),
      active_token?: Accounts.active_ingest_token?(),
      teammates: Accounts.teammate_progress(admin),
      smtp: Integrations.status(:smtp),
      github: Integrations.status(:github)
    )
  end

  defp load_checklist(socket), do: socket

  defp load_seen(%{assigns: %{live_action: :more}} = socket), do: socket

  defp load_seen(socket) do
    scope = socket.assigns.current_scope
    person = scope.user && scope.user.email
    {:ok, access} = Accounts.analytics_filters(scope, %{"person" => person}, :person)
    now = DateTime.utc_now()
    filters = Map.merge(access, %{since: DateTime.add(now, -30, :day), until: now})

    assign(socket,
      seen: Activity.last_seen(),
      latest_session: Geared.Analytics.Sessions.latest_personal_id(filters),
      devices: Geared.Activity.SessionDevices.health(filters, 3)
    )
  end

  defp load_own_tokens(socket) do
    tokens = Accounts.list_own_ingest_tokens(socket.assigns.current_scope)
    assign(socket, active_tokens: Enum.count(tokens, &is_nil(&1.revoked_at)))
  end

  # A new id after each token, so the page shows the default name again.
  defp own_form(id \\ "own_token"),
    do: to_form(%{"name" => "My token"}, as: :own_token, id: id)

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :auth?,
        assigns.tokens? or Accounts.secure_setup?() or assigns.cfg.token != ""
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/setup"}>
      <.page_header>
        Setup
      </.page_header>

      <nav id="setup-tabs" aria-label="Setup">
        <.pill_group>
          <.link
            :for={
              {action, label, path} <- [
                {:laptop, "This laptop", ~p"/setup"},
                {:more, "Other agents and by hand", ~p"/setup/more"}
              ]
            }
            id={"setup-tab-#{action}"}
            patch={path}
            aria-current={action == @live_action && "page"}
            class={pill_class()}
          >
            {label}
          </.link>
          <.link
            :if={@current_scope.role == "admin" && @current_scope.organization_name}
            id="setup-tab-organization"
            href="/setup/organization"
            class={pill_class()}
          >Organization</.link>
        </.pill_group>
      </nav>

      <%= if @live_action == :laptop do %>
        <section
          :if={@checklist?}
          id="setup-demo"
          class="flex flex-wrap items-center justify-between gap-4 rounded-xl border border-border bg-card p-5"
        >
          <div class="space-y-1">
            <h2 class="font-semibold">Explore sample data</h2>
            <p class="text-sm text-muted-foreground">
              See 28 days of activity from 10 developers across 3 teams. Your data stays separate.
            </p>
          </div>
          <.form
            for={@demo_form}
            id="demo-form"
            action="/setup/demo"
            method="post"
            phx-submit="prepare-demo"
            phx-trigger-action={@demo == :ready}
            class="flex flex-wrap items-center gap-2"
          >
            <.button id="start-demo" type="submit" disabled={@demo != :idle}>
              {if @demo == :idle, do: "Explore demo", else: "Preparing reports…"}
            </.button>
            <.button :if={!@active_token?} href="#step-token" variant="primary">Connect your first agent</.button>
          </.form>
        </section>

        <.card :if={@checklist?} id="setup-checklist" title="Set up Geared Community">
          <ol class="divide-y divide-border text-sm">
            <.step id="admin" label="Create an admin account" href={~p"/admin"} done={true} />
            <.step
              id="url"
              label="Set the application URL"
              href={~p"/settings/instance"}
              done={@url_ready?}
            />
            <.step id="token" label="Make an ingest token" href="#step-token" done={@active_token?} />
            <.step
              id="event"
              label="Send the first agent event"
              href="#first-event"
              done={@seen != %{}}
            />
            <.step
              id="smtp"
              label="Set up login email"
              href={~p"/settings/integrations#smtp"}
              done={@smtp in [:saved, :environment]}
              optional_for={@current_scope.user.id}
            />
            <.step
              id="github"
              label="Set up GitHub access for pull requests"
              href={~p"/settings/integrations#github"}
              done={@github in [:saved, :environment]}
              optional_for={@current_scope.user.id}
            />
            <.step
              id="backup"
              label="Create the first backup"
              href="/settings/instance/backups"
              done={@backup?}
              optional_for={@current_scope.user.id}
            />
          </ol>
          <h3 class="mt-5 font-semibold">Roll out to your team</h3>
          <p class="mt-1 text-xs text-muted-foreground">
            Counts exclude your account. Geared matches agent data to each teammate’s email address.
          </p>
          <ol id="team-rollout" class="divide-y divide-border text-sm">
            <.step
              id="invite"
              label="Invite another person"
              href={~p"/admin#people"}
              done={@teammates.total > 0}
              optional_for={@current_scope.user.id}
            />
            <.step
              id="sign-in"
              label="Have a teammate sign in"
              href={~p"/admin#people"}
              done={@teammates.signed_in > 0}
              optional_for={@current_scope.user.id}
            />
            <.step
              id="teammate-event"
              label="Receive agent data from a teammate"
              href={~p"/admin/rollout#rollout"}
              done={@teammates.connected > 0}
              optional_for={@current_scope.user.id}
            />
          </ol>
          <p :if={@teammates.total > 0} id="team-progress" class="mt-2 text-sm tabular-nums">
            {@teammates.signed_in} of {@teammates.total} signed in. {@teammates.connected} of {@teammates.total} sent agent data in the last 30 days.
            <.link navigate={~p"/adoption"} class="underline">View adoption</.link>
          </p>
          <p class="mt-2 text-xs text-muted-foreground">
            This checklist covers all laptops. Your browser remembers which optional steps you skip.
          </p>
        </.card>

        <.card
          id="step-token"
          title="1. Make an ingest token"
        >
          <details
            :if={
              @current_scope.organization_name && @url == "https://ingest.geared.team" &&
                (@tokens? or @current_scope.role == "admin")
            }
            id="cli-browser"
            class="mb-4 text-sm"
          >
            <summary class="cursor-pointer font-medium">Install with browser sign-in</summary>
            <p class="mt-2">
              If <code>geared install --help</code>
              lists <code>--browser</code>, run <code>geared install --browser</code>. Select your organization and enter the code from your terminal. The CLI saves a new personal token. Skip the manual token step below.
            </p>
          </details>
          <p :if={!@current_scope.user} class="text-sm text-muted-foreground">
            Create a token before you share this server. After you create the first token, every agent must send a valid token.
          </p>
          <p :if={@current_scope.user} class="text-sm text-muted-foreground">
            Geared assigns all events that use your token to your email. Use a separate token for each laptop so you can revoke it independently.
          </p>

          <div
            :if={@new_token}
            id="new-token"
            class="mt-3 rounded-xl border border-primary/40 bg-primary/5 p-4 text-sm"
          >
            <p>
              Copy your token now. Geared shows it only once. Keep it private.
            </p>
            <pre class="mt-2 select-all overflow-x-auto font-mono text-xs"><code>{@new_token}</code></pre>
          </div>

          <.button
            :if={!@new_token and !@current_scope.user}
            id="make-token"
            variant="primary"
            phx-click="make_token"
            class="mt-3"
          >
            Make a token
          </.button>

          <%= if @current_scope.user do %>
            <.form
              :if={@tokens? or @current_scope.user.role == "admin"}
              for={@own_form}
              id="own-token-form"
              phx-submit="make_token"
              class="mt-3 flex flex-wrap items-end gap-2"
            >
              <div class="w-64">
                <.input field={@own_form[:name]} label="Token name" placeholder="work laptop" />
              </div>
              <.button id="make-own-token" variant="primary" class="mb-2">Make my token</.button>
            </.form>
            <p
              :if={!@tokens? and @current_scope.user.role != "admin"}
              id="tokens-off"
              class="mt-3 text-sm"
            >
              This server has no tokens yet. An admin makes the first token. Then you can make your own token here.
            </p>

            <p :if={@active_tokens > 0} id="own-tokens-link" class="mt-3 text-sm">
              You have {@active_tokens} active {if @active_tokens == 1, do: "token", else: "tokens"}.
              <.link navigate={~p"/account"} class="font-medium underline">See or revoke them</.link>
            </p>
          <% end %>

          <details id="manual-token" class="mt-3 text-sm">
            <summary class="cursor-pointer">Use an existing token for manual setup</summary>
            <.form for={@form} id="token-paste-form" phx-change="change" class="mt-3 max-w-md">
              <.input
                field={@form[:token]}
                label="Token for the manual settings on the other tab"
                type="password"
                placeholder="gt_..."
                autocomplete="off"
                phx-debounce="200"
              />
            </.form>
          </details>
        </.card>

        <.card id="install-client" title="2. Install the Geared CLI">
          <p class="text-sm">
            <span :if={!@cli_version}>Use Homebrew on macOS or Linux.</span>
            Run this command on your laptop to connect Claude Code to {@url}.
            The CLI also connects Codex if <code>~/.codex</code>
            exists.
            <span :if={@auth?}>Paste your token at the terminal prompt. The terminal hides your input.</span>
          </p>
          <pre class="mt-2 select-all overflow-x-auto rounded-xl border border-border bg-background p-4 font-mono text-xs"><code id="install-command">{if @cli_version, do: install_command(@cfg.download, @auth?), else: client_install(@url, @auth?)}</code></pre>
          <div class="mt-2"><GearedWeb.Table.copy id="copy-install" text="install-command" /></div>
          <p class="mt-2 text-sm text-muted-foreground">
            Restart your agent. In Codex, open <code>/hooks</code>
            and trust the Geared hooks. Send a prompt.
          </p>
        </.card>

        <.card id="first-event" title="3. Check OpenTelemetry and hooks">
          <p class="mb-2 text-sm">
            After a prompt, check both timestamps for your agent. A trial without the CLI sends only OpenTelemetry data.
          </p>
          <%= if @seen == %{} do %>
            <p id="waiting" class="flex items-center gap-2 text-sm">
              Waiting for the first event. Claude Code sends events about 5 seconds after each prompt.
            </p>
            <p class="mt-2 text-sm text-muted-foreground">
              Nothing after a minute? Make sure that the machine of the agent can open {@url}. When this server has tokens, check the token in your agent settings.
            </p>
          <% else %>
            <p id="received" class="text-sm">
              <%= if @latest_session do %>
                <.button
                  id="open-session"
                  navigate={~p"/sessions/#{@latest_session}"}
                  variant="primary"
                >
                  Open your latest session
                </.button>
              <% else %>
                Geared received agent data.
                <.link navigate={~p"/sessions"} class="font-medium underline">View sessions</.link>
              <% end %>
            </p>
          <% end %>

          <table class="mt-3 w-full text-sm">
            <caption class="text-left text-xs text-muted-foreground">
              Latest events across all machines
            </caption>
            <thead>
              <tr>
                <.th>Agent</.th>
                <.th>OpenTelemetry</.th>
                <.th>Hook</.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={agent <- ~w(claude_code codex gemini_cli cursor opencode)}
                class="border-t border-border"
              >
                <td class="py-2 pr-4 font-medium">{agent_label(agent)}</td>
                <td class="py-2 pr-4"><.seen at={@seen[{agent, "otel"}]} /></td>
                <td class="py-2"><.seen at={@seen[{agent, "hook"}]} /></td>
              </tr>
            </tbody>
          </table>
        </.card>

        <details id="single-session" class="space-y-4">
          <summary class="cursor-pointer text-sm font-medium">
            Try one session without installing the client
          </summary>
          <.snippet
            id="claude-session"
            title="Try Claude Code for one session"
            code={claude_env(@cfg, @auth?)}
          >
            <:help>
              Run this command without the installer.
              <span :if={@auth?}>Enter your token at the terminal prompt.</span>
              Send a prompt to Claude Code. This command enables OpenTelemetry for this session only.
            </:help>
          </.snippet>

          <.snippet
            id="codex-session"
            title="Or start Codex with telemetry"
            code={if @auth?, do: "codex", else: AgentConfig.codex_flags(@cfg)}
          >
            <:help>
              <%= if @auth? do %>
                If the client did not configure Codex, merge the
                <.link patch={~p"/setup/more#codex-config"} class="underline">Codex settings</.link>
                into <code>~/.codex/config.toml</code>. Restart Codex. Send a prompt.
              <% else %>
                Run this command for one session. Send a prompt to Codex.
              <% end %>
            </:help>
          </.snippet>
        </details>

        <.card
          :if={@current_scope.role == "admin"}
          id="setup-rollout"
          title="Set up OpenTelemetry for your organization"
        >
          <p class="max-w-3xl text-sm">
            Use the Claude Code and Codex admin consoles to collect logs and metrics without the Geared client. Users can see the org or team token. Never share a personal token.
          </p>
          <.link
            id="setup-rollout-link"
            navigate={~p"/admin/rollout#rollout"}
            class="mt-2 inline-block text-sm font-medium underline"
          >
            Start guided setup
          </.link>
        </.card>

        <GearedWeb.DeviceDiagnostics.panel
          id="setup-devices"
          devices={@devices}
          cli_version={@cli_version}
          setup
          personal={@current_scope.user != nil}
        />
      <% end %>

      <%= if @live_action == :more do %>
        <h2 class="mt-4 text-base font-semibold">
          OpenTelemetry for every session
        </h2>
        <p class="text-sm text-muted-foreground">
          <code>geared install</code>
          configures hooks and OpenTelemetry for Claude Code. It also configures Codex if
          <code>~/.codex</code> exists. Skip the manual steps for agents that the client configured.
        </p>
        <p class="text-sm text-muted-foreground">
          For manual setup, back up your files first. Keep unrelated settings. Use the same ingest token for the client and both agents. Update all three when you replace the token.
          <span :if={@auth? and @cfg.token == ""}>
            Paste your token on <.link patch={~p"/setup"} class="underline">This laptop</.link>
            before you copy these settings.
          </span>
        </p>

        <.snippet
          id="claude-settings"
          title="Claude Code: every session on this machine"
          code={AgentConfig.claude_settings(@cfg)}
        >
          <:help>
            Merge these keys into one <code>env</code>
            block in <code>~/.claude/settings.json</code>. Check for separate log or metric endpoints and headers. They override the shared settings.
          </:help>
        </.snippet>

        <.snippet
          id="codex-config"
          title="Codex: every run on this machine"
          code={AgentConfig.codex_toml(@cfg)}
        >
          <:help>
            Merge these keys into one <code>[otel]</code>
            block in <code>~/.codex/config.toml</code>. Do not duplicate keys. Resolve conflicts with existing exporters or header helpers first.
          </:help>
        </.snippet>

        <%!-- The page updates on each new event. ignore_attributes keeps the toggle as the person left it. --%>
        <details
          id="manual-client"
          open={!@cli_version}
          phx-mounted={JS.ignore_attributes(["open"])}
          class="space-y-4"
        >
          <summary class="mt-4 cursor-pointer text-base font-semibold">
            Install the client or merge hooks by hand
          </summary>
          <.snippet id="client" title="The Geared client" code={client_install(@url, @auth?)}>
            <:help>
              The agent hooks call the <code>geared</code>
              client. It queues each event on the machine and sends it to Geared in the background. When Geared is down, the events wait in
              <code>~/.geared/queue</code>
              and go out with the next sync, so nothing is lost. It sends no command text and no tool output. For
              <code>git commit</code>
              and <code>gh pr create</code>
              it sends only the commit SHA and the pull request URL, and for other tool calls only sizes.
            </:help>
            <:help>
              <span :if={@auth?}>Enter your token at the terminal prompt. All hooks use the token that the client saves for {@url}.</span>
              Install it with Homebrew on macOS or Linux, or download the binary for your system from the releases of
              <a href="https://github.com/geared-team/geared-cli" class="underline">geared-team/geared-cli</a>
              and put it on the PATH. The source is in the same repository. Run
              <code>geared status</code> to see the queue.
            </:help>
          </.snippet>

          <.snippet id="claude-hooks" title="Claude Code: the hook" code={claude_hooks(@cfg)}>
            <:help>
              Merge the Geared entries into the <code>hooks</code>
              lists in <code>~/.claude/settings.json</code>. Keep other hooks. Add each Geared hook only once. The hooks send tool calls, turns, permission prompts, interrupts, notifications and session ends. Geared keeps only the pull request URL of
              <code>gh pr create</code>
              and the SHA of <code>git commit</code>. It drops the command output.
            </:help>
            <:help>
              The client reads each prompt on the machine and sends only fixed values: the length, the share of pasted text, flags such as "has a stack trace", and acknowledgements such as "continue". The prompt text never leaves the machine.
            </:help>
          </.snippet>

          <.snippet id="codex-hooks" title="Codex: the hook" code={AgentConfig.codex_hooks(@cfg)}>
            <:help>
              Merge the Geared entries into the <code>hooks</code>
              lists in <code>~/.codex/hooks.json</code>. Keep other hooks. Add each Geared hook only once.
            </:help>
          </.snippet>
        </details>

        <p class="text-sm text-muted-foreground">
          Restart each agent. In Codex, open <code>/hooks</code>. Trust the Geared hooks. Send a prompt to each agent. In <.link
            patch={~p"/setup#first-event"}
            class="underline"
          >Setup</.link>, check for new times under OpenTelemetry and Hook for each agent.
        </p>

        <h2 class="mt-4 text-base font-semibold">
          Other agents
        </h2>

        <.snippet id="gemini" title="Gemini CLI" code={gemini_settings(@cfg)}>
          <:help>
            Add these blocks to <code>~/.gemini/settings.json</code>. Gemini CLI sends OpenTelemetry over HTTP as JSON, and the hooks send commits, pull requests, turns, permission notifications, session ends and the configuration. Gemini CLI sends no cost, so Geared estimates it from the Google list prices.
          </:help>
        </.snippet>

        <.snippet id="cursor" title="Cursor" code={cursor_hooks(@cfg)}>
          <:help>
            Save this as <code>~/.cursor/hooks.json</code>. Cursor hooks send commits, pull requests, turns, interrupts, session ends and the person. The hooks send no tokens or cost. On the Enterprise plan, a Geared admin can turn on the Cursor team export on the Rollout tab of the admin page, which adds them.
          </:help>
        </.snippet>

        <.snippet id="opencode" title="OpenCode" code={@opencode_plugin}>
          <:help>
            Save this as <code>~/.config/opencode/plugins/geared.ts</code>
            and set <code>GEARED_SERVER</code>
            to {@url}. The plugin uses the token from the Geared client. OpenCode has no OpenTelemetry metrics, so the plugin sends tokens and cost itself. It also sends the prompts of a person, so OpenCode sessions get turns and human hours. The client keeps only the length and fixed features of a prompt. The plugin follows the OpenCode documentation and is not tested yet.
          </:help>
        </.snippet>
      <% end %>

      <p class="text-xs text-muted-foreground">
        Geared removes prompt text, model responses, tool arguments and tool output before it stores anything. Claude Code exports metrics every 60 seconds and events every 5 seconds.
      </p>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :href, :string, required: true
  attr :done, :boolean, required: true
  attr :optional_for, :integer, default: nil

  defp step(assigns) do
    ~H"""
    <li id={"check-#{@id}"} class="flex items-center gap-3 py-2" data-done={to_string(@done)}>
      <.icon
        name={if @done, do: "hero-check-circle", else: "hero-minus-circle"}
        class={["size-5 shrink-0", if(@done, do: "text-primary", else: "text-muted-foreground")]}
      />
      <.link href={@href} class="grow underline underline-offset-4 hover:text-primary">{@label}</.link>
      <span :if={@done || !@optional_for} class="text-xs text-muted-foreground">{if @done,
        do: "Done",
        else: "Pending"}</span>
      <button
        :if={@optional_for && !@done}
        id={"skip-#{@id}"}
        type="button"
        phx-hook=".SkipStep"
        phx-update="ignore"
        data-user={@optional_for}
        aria-label={"Skip optional step: #{@label}"}
        aria-pressed="false"
        class="group shrink-0 rounded-md px-2 py-1 text-xs hover:bg-muted"
      >
        <span class="group-aria-pressed:hidden">Skip (optional)</span>
        <span class="hidden group-aria-pressed:inline">Skipped · Undo</span>
      </button>
    </li>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SkipStep">
      export default {
        mounted() {
          const key = `geared:setup:${this.el.dataset.user}:${this.el.id}`
          try { this.el.ariaPressed = String(localStorage.getItem(key) === "1") } catch {}
          this.el.onclick = () => {
            const skip = this.el.ariaPressed !== "true"
            this.el.ariaPressed = String(skip)
            try { skip ? localStorage.setItem(key, "1") : localStorage.removeItem(key) } catch {}
          }
        }
      }
    </script>
    """
  end

  attr :at, :any, required: true

  defp seen(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-2 text-xs text-muted-foreground">
      {if @at, do: ago(@at), else: "nothing yet"}
    </span>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :code, :string, required: true
  slot :help

  defp snippet(assigns) do
    ~H"""
    <.card id={@id} title={@title}>
      <p :for={help <- @help} class="text-sm text-muted-foreground">{render_slot(help)}</p>
      <pre class="mt-3 select-all overflow-x-auto rounded-xl border border-border bg-background p-4 font-mono text-xs leading-relaxed"><code>{@code}</code></pre>
    </.card>
    """
  end

  defp install_command(url, auth?) do
    "curl -fsSL #{url}/install.sh | sh" <> if(auth?, do: " -s -- --token-stdin", else: "")
  end

  defp client_install(url, auth?) do
    install =
      if auth?,
        do: ClientController.token_install("geared", url),
        else: "geared install --server #{url}"

    """
    brew install geared-team/tap/geared-cli &&
    #{install} &&
    geared status\
    """
  end

  defp gemini_settings(c) do
    handler = [%{"type" => "command", "command" => AgentConfig.hook_command("gemini_cli", c)}]

    AgentConfig.pretty_json(%{
      "telemetry" =>
        %{
          "enabled" => true,
          "target" => "local",
          "otlpEndpoint" => c.url,
          "otlpProtocol" => "http"
        }
        |> Map.merge(if c.token == "", do: %{}, else: %{"otlpHeaders" => auth_header(c)}),
      "hooks" =>
        Map.new(
          ~w(AfterTool BeforeAgent AfterAgent SessionStart SessionEnd Notification),
          &{&1, [%{"hooks" => handler}]}
        )
    })
  end

  defp cursor_hooks(c) do
    handler = [%{"command" => AgentConfig.hook_command("cursor", c)}]

    AgentConfig.pretty_json(%{
      "version" => 1,
      "hooks" =>
        Map.new(
          ~w(afterShellExecution postToolUse postToolUseFailure beforeSubmitPrompt
             afterAgentResponse stop sessionStart sessionEnd),
          &{&1, handler}
        )
    })
  end

  defp claude_env(c, true) do
    command = claude_env(%{c | token: "$token"}, false)

    """
    bash -c 'IFS= read -rs -p "Geared token: " token </dev/tty || exit 1
    echo >&2
    #{command}'\
    """
  end

  defp claude_env(c, false) do
    vars = Enum.map(AgentConfig.claude_vars(c), fn {k, v} -> "#{k}=#{shell(v)} \\" end)
    Enum.join(vars ++ ["claude"], "\n")
  end

  defp claude_hooks(c),
    do: AgentConfig.pretty_json(%{"hooks" => AgentConfig.hooks("claude_code", c)})

  defp auth_header(c), do: %{"Authorization" => "Bearer #{c.token}"}

  defp shell(value), do: if(value =~ " ", do: ~s("#{value}"), else: value)
end
