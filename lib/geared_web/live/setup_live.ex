defmodule GearedWeb.SetupLive do
  @moduledoc """
  Leads a person from nothing to the first agent session: an ingest token,
  one command, and the first event. Then it shows the configuration that
  keeps telemetry on, links pull requests and connects the other agents.
  """

  use GearedWeb, :live_view

  alias Geared.{Accounts, Activity}
  alias GearedWeb.ClientController

  @plugin_path Path.expand("../../../priv/opencode/geared.ts", __DIR__)
  @external_resource @plugin_path
  @opencode_plugin File.read!(@plugin_path)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())

    {:ok,
     socket
     |> assign(form: to_form(%{"token" => ""}), new_token: nil, own_form: own_form())
     |> assign(opencode_plugin: @opencode_plugin, tokens?: Accounts.ingest_tokens?())
     |> load_own_tokens()
     |> assign(client?: ClientController.latest() != nil)
     |> load_seen()}
  end

  # The address that this browser used to open Geared, unless
  # GEARED_INGEST_URL is set (`ClientController.server_url/1`).
  @impl true
  def handle_params(_params, uri, socket) do
    url = uri |> URI.parse() |> ClientController.server_url()

    cfg = Map.merge(%{token: ""}, socket.assigns[:cfg] || %{})
    {:noreply, assign(socket, url: url, cfg: Map.put(cfg, :url, url))}
  end

  @impl true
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
         |> load_own_tokens()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, own_form: to_form(changeset, as: :own_token))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "An admin must make the first token.")}
    end
  end

  def handle_event("revoke_own", %{"id" => id}, socket) do
    Accounts.revoke_own_ingest_token(socket.assigns.current_scope, id)
    {:noreply, load_own_tokens(socket)}
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load_seen(socket)}

  defp load_seen(socket), do: assign(socket, seen: Activity.last_seen())

  defp load_own_tokens(socket),
    do: assign(socket, own_tokens: Accounts.list_own_ingest_tokens(socket.assigns.current_scope))

  # A new id after each token, so the page shows the default name again.
  defp own_form(id \\ "own_token"),
    do: to_form(%{"name" => "My token"}, as: :own_token, id: id)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/setup"}>
      <.page_header>
        Setup
        <:line>Connect an agent</:line>
        <:subtitle>
          Three steps: make a token, run one command, see the first event. The agents send nothing until you turn telemetry on.
        </:subtitle>
      </.page_header>

      <.card
        id="step-token"
        title={
          if @client?, do: "1. Make a token and install the client", else: "1. Make an ingest token"
        }
      >
        <p :if={!@current_scope.user} class="text-sm text-muted-foreground">
          One token for the whole org is enough. After the first token, Geared refuses data without a valid token. Make one before other people can reach Geared. A single developer on one machine can skip this step.
        </p>
        <p :if={@current_scope.user} class="text-sm text-muted-foreground">
          Make your own token. Geared puts your email on every row that comes with your token, also when the agent sends another email. You can make one token for each laptop and revoke a token when you lose the laptop.
        </p>

        <div
          :if={@new_token}
          id="new-token"
          class="mt-3 rounded-xl border border-primary/40 bg-primary/5 p-4 text-sm"
        >
          <p>
            The new token. The commands below contain it. Copy it now: Geared shows it only once.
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

          <div :if={@own_tokens != []} id="own-tokens" class="mt-4 overflow-x-auto">
            <h3 class="text-sm font-semibold">Your tokens</h3>
            <table class="mt-2 w-full text-sm">
              <thead>
                <tr>
                  <.th>Name</.th>
                  <.th>Made</.th>
                  <.th>Last used</.th>
                  <.th>Status</.th>
                  <.th></.th>
                </tr>
              </thead>
              <tbody>
                <tr :for={t <- @own_tokens} id={"own-token-#{t.id}"} class="border-t border-border">
                  <td class="py-2.5 pr-4">{t.name}</td>
                  <td class="py-2.5 pr-4 text-xs text-muted-foreground">
                    {Calendar.strftime(t.inserted_at, "%Y-%m-%d")}
                  </td>
                  <td class="py-2.5 pr-4 text-xs text-muted-foreground">{last_used(t)}</td>
                  <td class="py-2.5 pr-4 text-xs">
                    {if t.revoked_at, do: "revoked", else: "active"}
                  </td>
                  <td class="py-2 text-right">
                    <.button
                      :if={is_nil(t.revoked_at)}
                      variant="ghost"
                      phx-click="revoke_own"
                      phx-value-id={t.id}
                      data-confirm={"Revoke #{t.name}? Agents that use it stop sending data."}
                    >
                      Revoke
                    </.button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        <% end %>

        <.form for={@form} id="token-paste-form" phx-change="change" class="mt-3 max-w-md">
          <.input
            field={@form[:token]}
            label={if @tokens?, do: "Paste a token (required)", else: "Or paste a token (optional)"}
            placeholder="gt_..."
            autocomplete="off"
            phx-debounce="200"
          />
        </.form>
        <p class="text-sm text-muted-foreground">
          <%= if @tokens? do %>
            This server has tokens, so it refuses data without a valid token. Paste a token to put it into the commands.
            <span :if={@current_scope.role == "admin"}>
              Make org tokens and team tokens for many laptops on the admin page.
            </span>
          <% else %>
            This server has no tokens yet, so it accepts data without a token.
          <% end %>
        </p>

        <div :if={@client?} id="install-client" class="mt-4">
          <p class="text-sm">
            Then run this command on each laptop. It installs the Geared client, adds its hooks to Claude Code and to Codex when Codex is installed, and turns on Claude Code telemetry, so cost and tokens arrive too. Codex telemetry still needs step 2.
          </p>
          <pre class="mt-2 select-all overflow-x-auto rounded-xl border border-border bg-background p-4 font-mono text-xs"><code>{install_command(@cfg)}</code></pre>
          <p class="mt-2 text-sm text-muted-foreground">
            Restart Claude Code after the command. Run <code>geared update</code>
            to get the newest client from GitHub.
          </p>
        </div>
      </.card>

      <.snippet
        id="claude-session"
        title="2. Start Claude Code with telemetry"
        code={claude_env(@cfg)}
      >
        <:help>
          Paste this into a terminal and give Claude Code a prompt. The command changes no file, and only this session sends data. The agent sends to {@url}.
        </:help>
      </.snippet>

      <.snippet id="codex-session" title="Or start Codex with telemetry" code={codex_flags(@cfg)}>
        <:help>Codex reads the configuration from flags, so only this run sends data.</:help>
      </.snippet>

      <.card id="first-event" title="3. See the first event">
        <%= if @seen == %{} do %>
          <p id="waiting" class="flex items-center gap-2 text-sm">
            <span class="inline-block size-2 animate-pulse rounded-full bg-primary" />
            Waiting for the first event. Claude Code sends events about 5 seconds after each prompt.
          </p>
          <p class="mt-2 text-sm text-muted-foreground">
            Nothing after a minute? Make sure that the machine of the agent can open {@url}. When this server has tokens, make sure that the command has the token.
          </p>
        <% else %>
          <p id="received" class="flex items-center gap-2 text-sm">
            <span class="inline-block size-2 rounded-full bg-success glow" /> Geared received data.
            <.link navigate={~p"/"} class="font-medium underline">Open the home page</.link>
            to see the session.
          </p>
        <% end %>

        <table class="mt-3 w-full text-sm">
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

      <h2 class="mt-4 text-base font-semibold">
        Keep telemetry on
      </h2>

      <.snippet
        id="claude-settings"
        title="Claude Code: every session on this machine"
        code={claude_settings(@cfg)}
      >
        <:help>
          Add the <code>env</code>
          block to <code>~/.claude/settings.json</code>. Merge it with an <code>env</code>
          block that the file already has. This change applies to every new session.
        </:help>
      </.snippet>

      <.snippet
        id="claude-managed"
        title="Claude Code: every machine in a company"
        code={claude_managed(@cfg)}
      >
        <:help>
          IT deploys the <code>env</code>
          and <code>hooks</code>
          blocks in <code>managed-settings.json</code>:
          <code>/Library/Application Support/ClaudeCode/</code>
          on macOS, <code>/etc/claude-code/</code>
          on Linux, <code>C:\Program Files\ClaudeCode\</code>
          on Windows. A user cannot override managed settings from their own settings files. The hooks need the Geared client on each machine (see below). Use an org token or a team token from the admin page here. A person token puts the email of its person on the data of every machine.
        </:help>
      </.snippet>

      <.snippet
        id="codex-config"
        title="Codex: every run on this machine"
        code={codex_toml(@cfg)}
      >
        <:help>
          Add this block to <code>~/.codex/config.toml</code>. After you make a new token, put the new token into this block. Use the same token as the hooks, so OpenTelemetry and the hooks name the same person.
        </:help>
      </.snippet>

      <h2 class="mt-4 text-base font-semibold">
        Link pull requests
      </h2>

      <.snippet id="github" title="GitHub access" code={github_env()}>
        <:help>
          Geared reads the linked pull requests from GitHub, read-only. Give it a token that can read pull requests and contents. Set the variable before <code>docker compose up -d</code>, which starts Geared again with it.
        </:help>
      </.snippet>

      <%!-- The page updates on each new event. ignore_attributes keeps the toggle as the person left it. --%>
      <details
        id="manual-client"
        open={!@client?}
        phx-mounted={JS.ignore_attributes(["open"])}
        class="space-y-4"
      >
        <summary class="mt-4 cursor-pointer text-base font-semibold">
          Install the client and the hooks by hand
        </summary>
        <.snippet id="client" title="The Geared client" code={client_install()}>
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
            Install it with Homebrew on macOS or Linux, or download the binary for your system from the releases of
            <a href="https://github.com/geared-team/geared-cli" class="underline">geared-team/geared-cli</a>
            and put it on the PATH. The source is in the same repository. Run
            <code>geared status</code>
            to see the queue.
          </:help>
        </.snippet>

        <.snippet id="claude-hooks" title="Claude Code: the hook" code={claude_hooks(@cfg)}>
          <:help>
            Add the <code>hooks</code>
            block to <code>~/.claude/settings.json</code>
            after you install the client. Merge it with the hooks that the file already has. The hooks send tool calls, turns, permission prompts, interrupts, notifications and session ends. Geared keeps only the pull request URL of
            <code>gh pr create</code>
            and the SHA of <code>git commit</code>. It drops the command output.
          </:help>
          <:help>
            The client reads each prompt on the machine and sends only fixed values: the length, the share of pasted text, flags such as "has a stack trace", and acknowledgements such as "continue". The prompt text never leaves the machine.
          </:help>
        </.snippet>

        <.snippet id="codex-hooks" title="Codex: the hook" code={codex_hooks(@cfg)}>
          <:help>
            Add this block to <code>~/.codex/hooks.json</code>, or to
            <code>/etc/codex/hooks.json</code>
            for every user of a machine. Merge it with the hooks that the file already has.
          </:help>
          <:help>
            Codex runs a new hook only after you trust it. Open <code>/hooks</code>
            in Codex once and trust the Geared hook.
          </:help>
        </.snippet>
      </details>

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
          Save this as <code>~/.cursor/hooks.json</code>. Cursor hooks send commits, pull requests, turns, interrupts, session ends and the person. On the Enterprise plan, a Cursor admin can also turn on the OpenTelemetry export in the Cursor team settings: point it at this Geared address with an org token or a team token from the admin page as the bearer header. Do not use a person token for this export: Geared puts the email of its person on the rows of every Cursor user. A person token is only for the laptop of its person. Then Geared reads the tokens of each request and estimates the cost from the list prices. Without the export, Geared shows Cursor sessions without tokens or cost.
        </:help>
      </.snippet>

      <.snippet id="opencode" title="OpenCode" code={@opencode_plugin}>
        <:help>
          Save this as <code>~/.config/opencode/plugins/geared.ts</code>
          and set <code>GEARED_SERVER</code>
          to {@url}, and <code>GEARED_TOKEN</code>
          to the ingest token. OpenCode has no OpenTelemetry metrics, so the plugin sends tokens and cost itself. It also sends the prompts of a person, so OpenCode sessions get turns and human hours. The client keeps only the length and fixed features of a prompt. The plugin follows the OpenCode documentation and is not tested yet.
        </:help>
      </.snippet>

      <p class="text-xs text-muted-foreground">
        Geared removes prompt text, model responses, tool arguments and tool output before it stores anything. Claude Code exports metrics every 60 seconds and events every 5 seconds.
      </p>
    </Layouts.app>
    """
  end

  attr :at, :any, required: true

  defp seen(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-2 text-xs text-muted-foreground">
      <span class={[
        "inline-block size-2 rounded-full",
        if(@at, do: "bg-success glow", else: "bg-border")
      ]} />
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

  defp install_command(%{url: url, token: ""}), do: "curl -fsSL #{url}/install.sh | sh"
  defp install_command(c), do: "curl -fsSL #{c.url}/install.sh | sh -s -- #{c.token}"

  defp client_install do
    """
    brew install geared-team/tap/geared-cli
    geared status\
    """
  end

  defp gemini_settings(c) do
    handler = [%{"type" => "command", "command" => hook_command("gemini_cli", c)}]

    Jason.encode!(
      %{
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
      },
      pretty: true
    )
  end

  defp cursor_hooks(c) do
    handler = [%{"command" => hook_command("cursor", c)}]

    Jason.encode!(
      %{
        "version" => 1,
        "hooks" =>
          Map.new(
            ~w(afterShellExecution postToolUse postToolUseFailure beforeSubmitPrompt
               afterAgentResponse stop sessionStart sessionEnd),
            &{&1, handler}
          )
      },
      pretty: true
    )
  end

  defp github_env do
    """
    GEARED_GITHUB_TOKEN=<a token that can read pull requests>\
    """
  end

  defp claude_env(c) do
    vars = Enum.map(claude_vars(c), fn {k, v} -> "#{k}=#{shell(v)} \\" end)
    Enum.join(vars ++ ["claude"], "\n")
  end

  defp claude_settings(c),
    do: Jason.encode!(%{"env" => Jason.OrderedObject.new(claude_vars(c))}, pretty: true)

  defp claude_hooks(c), do: Jason.encode!(%{"hooks" => hooks("claude_code", c)}, pretty: true)

  defp claude_managed(c) do
    Jason.encode!(
      Jason.OrderedObject.new([
        {"env", Jason.OrderedObject.new(claude_vars(c))},
        {"hooks", hooks("claude_code", c)}
      ]),
      pretty: true
    )
  end

  defp codex_hooks(c),
    do: Jason.encode!(%{"hooks" => hooks("codex", c)}, pretty: true)

  # Claude Code and Codex use the same hooks shape. Each agent gets the
  # events that its documentation lists:
  # - PostToolUse: commits, pull requests and the size of every tool result.
  # - UserPromptSubmit and Stop: the start and end of each turn, for human
  #   time, with the prompt features and `ended_with_question`.
  # - SessionStart and SessionEnd: the configuration fingerprint and the end.
  # - SubagentStart and SubagentStop: the start and end of each subagent.
  # - PermissionRequest: the time when a permission prompt opens.
  # - Claude Code Notification: `idle_prompt` and `permission_prompt`.
  # - Claude Code PostToolUseFailure: `is_interrupt`.
  # - Codex Interrupt: an interrupted turn. Its timeout is at most 3 s.
  @shared_hooks ~w(PostToolUse UserPromptSubmit Stop SessionStart SessionEnd SubagentStart
                   SubagentStop PermissionRequest)
  @agent_hooks %{
    "claude_code" => ~w(Notification PostToolUseFailure),
    "codex" => ~w(Interrupt)
  }

  defp hooks(agent, c) do
    handler = [
      %{"type" => "command", "command" => hook_command(agent, c), "timeout" => 3}
    ]

    Map.new(@shared_hooks ++ @agent_hooks[agent], &{&1, [%{"hooks" => handler}]})
  end

  # The hook command for both agents. The Geared client queues the event on
  # the machine and sends it in the background, with retries. It always
  # exits 0, so it never fails the tool call.
  @doc false
  def hook_command(agent, c) do
    token_flag = if c.token == "", do: "", else: " --token #{c.token}"
    "geared hook --agent #{agent} --server #{c.url}#{token_flag}"
  end

  defp claude_vars(c) do
    [
      {"CLAUDE_CODE_ENABLE_TELEMETRY", "1"},
      {"OTEL_METRICS_EXPORTER", "otlp"},
      {"OTEL_LOGS_EXPORTER", "otlp"},
      {"OTEL_LOG_TOOL_DETAILS", "1"},
      {"OTEL_EXPORTER_OTLP_ENDPOINT", c.url}
    ] ++ token_var(c.token)
  end

  defp token_var(""), do: []
  defp token_var(token), do: [{"OTEL_EXPORTER_OTLP_HEADERS", "Authorization=Bearer #{token}"}]

  defp auth_header(c), do: %{"Authorization" => "Bearer #{c.token}"}

  defp shell(value), do: if(value =~ " ", do: ~s("#{value}"), else: value)

  # The Codex exporter settings, with the token header when there is one.
  defp codex_exporter(c, signal) do
    headers =
      if c.token == "", do: "", else: ~s(, headers = { "Authorization" = "Bearer #{c.token}" })

    ~s({ otlp-http = { endpoint = "#{c.url}/v1/#{signal}", protocol = "binary"#{headers} } })
  end

  defp codex_flags(c) do
    """
    codex \\
      -c 'otel.exporter=#{codex_exporter(c, "logs")}' \\
      -c 'otel.metrics_exporter=#{codex_exporter(c, "metrics")}'\
    """
  end

  defp codex_toml(c) do
    """
    [otel]
    log_user_prompt = false
    exporter = #{codex_exporter(c, "logs")}
    metrics_exporter = #{codex_exporter(c, "metrics")}\
    """
  end
end
