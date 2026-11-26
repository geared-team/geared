defmodule GearedWeb.SetupLive do
  @moduledoc "Shows the configuration that sends Claude Code and Codex telemetry to this server."

  use GearedWeb, :live_view

  alias Geared.{Accounts, Activity}

  @plugin_path Path.expand("../../../client/opencode/geared.ts", __DIR__)
  @external_resource @plugin_path
  @opencode_plugin File.read!(@plugin_path)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())

    {:ok,
     socket
     |> assign(url: GearedWeb.Endpoint.url())
     |> assign(form: to_form(%{"team" => "", "token" => ""}))
     |> assign(cfg: %{url: GearedWeb.Endpoint.url(), team: "", token: ""})
     |> assign(opencode_plugin: @opencode_plugin, tokens?: Accounts.ingest_tokens?())
     |> load_seen()}
  end

  @impl true
  def handle_event("change", %{"team" => team, "token" => token}, socket) do
    team = team |> String.trim() |> String.replace(~r/[^A-Za-z0-9_.-]/, "-")
    token = token |> String.trim() |> String.replace(~r/[^A-Za-z0-9_-]/, "")

    {:noreply,
     assign(socket,
       cfg: %{socket.assigns.cfg | team: team, token: token},
       form: to_form(%{"team" => team, "token" => token})
     )}
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load_seen(socket)}

  defp load_seen(socket), do: assign(socket, seen: Activity.last_seen())

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Setup">
        Connect an agent
        <:subtitle>
          Geared receives OpenTelemetry over HTTP, with protobuf or JSON. The agents send nothing until you turn telemetry on.
        </:subtitle>
      </.page_header>

      <div class="grid gap-3 md:grid-cols-2">
        <.card id="seen" title="Data received">
          <table class="w-full text-sm">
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

        <.card id="how" title="What Geared receives">
          <ul class="list-disc space-y-1 pl-4 text-sm text-muted-foreground">
            <li>
              OpenTelemetry: sessions, tokens, cost, tool results, permission decisions and active time.
            </li>
            <li>
              The hook: the pull request URL of <code>gh pr create</code>
              and the commit SHA and repository of <code>git commit</code>.
            </li>
            <li>GitHub: the state, size and code survival of the linked pull requests.</li>
          </ul>
        </.card>
      </div>

      <.form
        for={@form}
        id="team-form"
        phx-change="change"
        class="grid max-w-2xl gap-3 sm:grid-cols-2"
      >
        <.input
          field={@form[:token]}
          label={if @tokens?, do: "Ingest token (required)", else: "Ingest token (optional)"}
          placeholder="gt_..."
          autocomplete="off"
          phx-debounce="200"
        />
        <.input
          field={@form[:team]}
          label="Team name, without a token"
          placeholder="platform"
          phx-debounce="200"
        />
      </.form>
      <p class="max-w-2xl text-sm text-muted-foreground">
        An admin makes ingest tokens on the admin page. The token decides the team, so the team name is only for a server without tokens.
        <%= if @tokens? do %>
          This server has tokens, so it refuses data without a valid token.
        <% else %>
          This server has no tokens yet, so it accepts data without a token.
        <% end %>
      </p>

      <.snippet id="client" title="The Geared client" code={client_install()}>
        <:help>
          The agent hooks call the <code>geared</code>
          client. It queues each event on the machine and sends it to Geared in the background. When Geared is down, the events wait in
          <code>~/.geared/queue</code>
          and go out with the next sync, so nothing is lost. It sends only the events of
          <code>git commit</code>
          and <code>gh pr create</code>.
        </:help>
        <:help>
          Build it from the <code>client</code>
          folder of the Geared repository and put it on the PATH. Run <code>geared status</code>
          to see the queue.
        </:help>
      </.snippet>

      <.snippet id="claude-session" title="Claude Code: one session" code={claude_env(@cfg)}>
        <:help>
          Run this in a terminal. Only this session sends data. This test sends OpenTelemetry only. The hook that links pull requests is in the settings below.
        </:help>
      </.snippet>

      <.snippet
        id="claude-settings"
        title="Claude Code: every session on this machine"
        code={claude_settings(@cfg)}
      >
        <:help>
          Add the <code>env</code>
          and <code>hooks</code>
          blocks to <code>~/.claude/settings.json</code>. This change applies to every new session.
        </:help>
        <:help>
          The <code>env</code>
          block turns on OpenTelemetry. The hook runs after each Bash command and sends the result to Geared, with the repository and the commit. Geared keeps only the pull request URL of
          <code>gh pr create</code>
          and the SHA of <code>git commit</code>. It drops the command output.
        </:help>
      </.snippet>

      <.snippet
        id="claude-managed"
        title="Claude Code: every machine in a company"
        code={claude_settings(@cfg)}
      >
        <:help>
          IT deploys the same <code>env</code>
          and <code>hooks</code>
          blocks in <code>managed-settings.json</code>:
          <code>/Library/Application Support/ClaudeCode/</code>
          on macOS, <code>/etc/claude-code/</code>
          on Linux, <code>C:\Program Files\ClaudeCode\</code>
          on Windows. A user cannot override managed settings from their own settings files.
        </:help>
      </.snippet>

      <.snippet id="codex-session" title="Codex: one run" code={codex_flags(@cfg)}>
        <:help>Codex reads the configuration from flags, so only this run sends data.</:help>
      </.snippet>

      <.snippet
        id="codex-config"
        title="Codex: every run on this machine"
        code={codex_toml(@cfg)}
      >
        <:help>Add this block to <code>~/.codex/config.toml</code>.</:help>
      </.snippet>

      <.snippet id="codex-hooks" title="Codex: the hook" code={codex_hooks(@cfg)}>
        <:help>
          Add this block to <code>~/.codex/hooks.json</code>, or to <code>/etc/codex/hooks.json</code>
          for every user of a machine. Merge it with the hooks that the file already has.
        </:help>
        <:help>
          Codex runs a new hook only after you trust it. Open <code>/hooks</code>
          in Codex once and trust the Geared hook.
        </:help>
      </.snippet>

      <.snippet id="gemini" title="Gemini CLI" code={gemini_settings(@cfg)}>
        <:help>
          Add these blocks to <code>~/.gemini/settings.json</code>. Gemini CLI sends OpenTelemetry over HTTP as JSON, and the hooks send commits, pull requests, turn ends and the configuration. Gemini CLI sends no cost, and Geared has no Gemini prices yet.
        </:help>
      </.snippet>

      <.snippet id="cursor" title="Cursor" code={cursor_hooks(@cfg)}>
        <:help>
          Save this as <code>~/.cursor/hooks.json</code>. Cursor hooks send commits, pull requests, turn ends and the person. Cursor sends OpenTelemetry only on the Enterprise plan, so Geared shows Cursor sessions without tokens or cost.
        </:help>
      </.snippet>

      <.snippet id="opencode" title="OpenCode" code={@opencode_plugin}>
        <:help>
          Save this as <code>~/.config/opencode/plugins/geared.ts</code>
          and set <code>GEARED_SERVER</code>
          to {@url}, and <code>GEARED_TOKEN</code>
          to the ingest token. OpenCode has no OpenTelemetry metrics, so the plugin sends tokens and cost itself. The plugin follows the OpenCode documentation and is not tested yet.
        </:help>
      </.snippet>

      <.snippet id="github" title="Pull requests: GitHub access" code={github_env()}>
        <:help>
          Geared reads the linked pull requests from GitHub, read-only. Give it a token that can read pull requests and contents. Without a token, Geared uses the login of the GitHub CLI (<code>gh auth token</code>) on the machine that runs Geared.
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
    <span class="inline-flex items-center gap-2 font-mono text-xs text-muted-foreground">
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

  defp client_install do
    """
    cargo install --path client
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
        "hooks" => %{
          "AfterTool" => [%{"hooks" => handler}],
          "BeforeAgent" => [%{"hooks" => handler}],
          "AfterAgent" => [%{"hooks" => handler}],
          "SessionStart" => [%{"hooks" => handler}]
        }
      },
      pretty: true
    )
  end

  defp cursor_hooks(c) do
    handler = [%{"command" => hook_command("cursor", c)}]

    Jason.encode!(
      %{
        "version" => 1,
        "hooks" => %{
          "afterShellExecution" => handler,
          "postToolUse" => handler,
          "beforeSubmitPrompt" => handler,
          "stop" => handler,
          "sessionStart" => handler
        }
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

  defp claude_settings(c) do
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

  # Both agents use the same hooks shape: a PostToolUse command hook on the
  # Bash tool.
  # PostToolUse gives commits, pull requests and the size of every tool
  # result. UserPromptSubmit and Stop give the start and end of each turn,
  # for human time. SessionStart gives the configuration fingerprint.
  # SubagentStart and SubagentStop give the start and end of each subagent.
  defp hooks(agent, c) do
    handler = [
      %{"type" => "command", "command" => hook_command(agent, c), "timeout" => 5}
    ]

    %{
      "PostToolUse" => [%{"hooks" => handler}],
      "UserPromptSubmit" => [%{"hooks" => handler}],
      "Stop" => [%{"hooks" => handler}],
      "SessionStart" => [%{"hooks" => handler}],
      "SubagentStart" => [%{"hooks" => handler}],
      "SubagentStop" => [%{"hooks" => handler}]
    }
  end

  # The hook command for both agents. The Geared client queues the event on
  # the machine and sends it in the background, with retries. It always
  # exits 0, so it never fails the tool call.
  @doc false
  def hook_command(agent, c) do
    team_flag = if c.team == "", do: "", else: " --team #{c.team}"
    token_flag = if c.token == "", do: "", else: " --token #{c.token}"
    "geared hook --agent #{agent} --server #{c.url}#{team_flag}#{token_flag}"
  end

  defp claude_vars(c) do
    [
      {"CLAUDE_CODE_ENABLE_TELEMETRY", "1"},
      {"OTEL_METRICS_EXPORTER", "otlp"},
      {"OTEL_LOGS_EXPORTER", "otlp"},
      {"OTEL_EXPORTER_OTLP_ENDPOINT", c.url}
    ] ++ token_var(c.token) ++ team_var(c.team)
  end

  defp token_var(""), do: []
  defp token_var(token), do: [{"OTEL_EXPORTER_OTLP_HEADERS", "Authorization=Bearer #{token}"}]

  defp team_var(""), do: []
  defp team_var(team), do: [{"OTEL_RESOURCE_ATTRIBUTES", "team.name=#{team}"}]

  defp auth_header(c), do: %{"Authorization" => "Bearer #{c.token}"}

  defp shell(value), do: if(value =~ " ", do: ~s("#{value}"), else: value)

  # The Codex exporter settings, with the token header when there is one.
  defp codex_exporter(c, signal) do
    headers =
      if c.token == "", do: "", else: ~s(, headers = { "Authorization" = "Bearer #{c.token}" })

    ~s({ otlp-http = { endpoint = "#{c.url}/v1/#{signal}", protocol = "binary"#{headers} } })
  end

  defp codex_flags(c) do
    prefix = Enum.map(team_var(c.team), fn {k, v} -> "#{k}=#{v} " end) |> Enum.join()

    """
    #{prefix}codex \\
      -c 'otel.exporter=#{codex_exporter(c, "logs")}' \\
      -c 'otel.metrics_exporter=#{codex_exporter(c, "metrics")}'\
    """
  end

  defp codex_toml(c) do
    team_line =
      if c.team == "",
        do: "",
        else:
          "\n# Also set OTEL_RESOURCE_ATTRIBUTES=team.name=#{c.team} in the shell that starts Codex."

    """
    [otel]
    log_user_prompt = false
    exporter = #{codex_exporter(c, "logs")}
    metrics_exporter = #{codex_exporter(c, "metrics")}#{team_line}\
    """
  end
end
