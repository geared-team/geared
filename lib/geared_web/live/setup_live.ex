defmodule GearedWeb.SetupLive do
  @moduledoc "Shows the configuration that sends Claude Code and Codex telemetry to this server."

  use GearedWeb, :live_view

  alias Geared.Activity

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())

    {:ok,
     socket
     |> assign(url: GearedWeb.Endpoint.url(), form: to_form(%{"team" => ""}), team: "")
     |> assign(import: nil, import_result: nil)
     |> load_seen()}
  end

  @impl true
  def handle_event("change", %{"team" => team}, socket) do
    team = team |> String.trim() |> String.replace(~r/[^A-Za-z0-9_.-]/, "-")
    {:noreply, assign(socket, team: team, form: to_form(%{"team" => team}))}
  end

  def handle_event("import", _params, socket) do
    task =
      Task.Supervisor.async_nolink(Geared.TaskSupervisor, fn ->
        Geared.Import.run(team: blank(socket.assigns.team))
      end)

    {:noreply, assign(socket, import: task.ref, import_result: nil)}
  end

  @impl true
  def handle_info({ref, result}, %{assigns: %{import: ref}} = socket) do
    Process.demonitor(ref, [:flush])
    {:noreply, socket |> assign(import: nil, import_result: result) |> load_seen()}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{assigns: %{import: ref}} = socket) do
    {:noreply,
     socket |> assign(import: nil) |> put_flash(:error, "The import failed. See the server log.")}
  end

  def handle_info({:ingested, _}, socket), do: {:noreply, load_seen(socket)}

  defp blank(""), do: nil
  defp blank(team), do: team

  defp load_seen(socket), do: assign(socket, seen: Activity.last_seen_by_agent())

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.page_header eyebrow="Setup">
        Connect an agent
        <:subtitle>
          Geared receives OpenTelemetry over HTTP, with protobuf or JSON. The agents send nothing until you turn telemetry on.
        </:subtitle>
      </.page_header>

      <div class="grid gap-3 md:grid-cols-2">
        <.card id="seen" title="Data received">
          <ul class="space-y-2 text-sm">
            <li :for={agent <- ["claude_code", "codex"]} class="flex items-center gap-3">
              <span class={[
                "inline-block size-2.5 rounded-full",
                if(@seen[agent], do: "bg-success glow", else: "bg-border")
              ]} />
              <span class="w-28 font-medium">{agent_label(agent)}</span>
              <span class="font-mono text-xs text-muted-foreground">
                {if @seen[agent],
                  do: "last event #{ago(@seen[agent])}",
                  else: "nothing yet"}
              </span>
            </li>
          </ul>
        </.card>

        <.card id="import" title="Import local history">
          <p class="text-sm text-muted-foreground">
            Reads the Claude Code and Codex transcripts of the last 30 days on the machine that runs Geared. Geared keeps sizes, counts and command prefixes, not prompt text or tool output. Sessions that already sent telemetry are not imported again.
          </p>
          <.button
            id="import-button"
            phx-click="import"
            disabled={@import != nil}
            variant="primary"
            class="mt-4"
          >
            {if @import, do: "Importing…", else: "Import the last 30 days"}
          </.button>
          <p :if={@import_result} id="import-result" class="mt-3 font-mono text-xs">
            Imported {@import_result.rows_inserted} rows from {@import_result.sessions} sessions in {Float.round(
              @import_result.milliseconds / 1000,
              1
            )} s.
          </p>
        </.card>
      </div>

      <.form for={@form} id="team-form" phx-change="change" class="max-w-sm">
        <.input
          field={@form[:team]}
          label="Team name (optional)"
          placeholder="platform"
          phx-debounce="200"
        />
      </.form>

      <.snippet id="claude-session" title="Claude Code: one session" code={claude_env(@url, @team)}>
        <:help>
          Run this in a terminal. Only this session sends data. This test sends OpenTelemetry only. The hook that links pull requests is in the settings below.
        </:help>
      </.snippet>

      <.snippet
        id="claude-settings"
        title="Claude Code: every session on this machine"
        code={claude_settings(@url, @team)}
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
        code={claude_settings(@url, @team)}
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

      <.snippet id="codex-session" title="Codex: one run" code={codex_flags(@url, @team)}>
        <:help>Codex reads the configuration from flags, so only this run sends data.</:help>
      </.snippet>

      <.snippet
        id="codex-config"
        title="Codex: every run on this machine"
        code={codex_toml(@url, @team)}
      >
        <:help>Add this block to <code>~/.codex/config.toml</code>.</:help>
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

  defp github_env do
    """
    GEARED_GITHUB_TOKEN=<a token that can read pull requests>\
    """
  end

  defp claude_env(url, team) do
    vars = Enum.map(claude_vars(url, team), fn {k, v} -> "#{k}=#{v} \\" end)
    Enum.join(vars ++ ["claude"], "\n")
  end

  defp claude_settings(url, team) do
    Jason.encode!(
      Jason.OrderedObject.new([
        {"env", Jason.OrderedObject.new(claude_vars(url, team))},
        {"hooks",
         %{
           "PostToolUse" => [
             %{
               "matcher" => "Bash",
               "hooks" => [%{"type" => "command", "command" => hook_command("claude_code", url)}]
             }
           ]
         }}
      ]),
      pretty: true
    )
  end

  # The hook command for both agents. It sends the hook JSON from stdin with
  # the repository, HEAD and the OpenTelemetry resource attributes. It never
  # fails the tool call, and it waits at most 3 seconds.
  @doc false
  def hook_command(agent, url) do
    ~s(curl -sS --connect-timeout 1 -m 3 -o /dev/null -H 'content-type: application/json' ) <>
      ~s(-H 'x-geared-agent: #{agent}' ) <>
      ~s(-H "x-geared-repo: $\(git remote get-url origin 2>/dev/null\)" ) <>
      ~s(-H "x-geared-head: $\(git rev-parse HEAD 2>/dev/null\)" ) <>
      ~s(-H "x-geared-resource: $OTEL_RESOURCE_ATTRIBUTES" ) <>
      ~s(--data-binary @- #{url}/v1/hooks || true)
  end

  defp claude_vars(url, team) do
    [
      {"CLAUDE_CODE_ENABLE_TELEMETRY", "1"},
      {"OTEL_METRICS_EXPORTER", "otlp"},
      {"OTEL_LOGS_EXPORTER", "otlp"},
      {"OTEL_EXPORTER_OTLP_ENDPOINT", url}
    ] ++ team_var(team)
  end

  defp team_var(""), do: []
  defp team_var(team), do: [{"OTEL_RESOURCE_ATTRIBUTES", "team.name=#{team}"}]

  defp codex_flags(url, team) do
    prefix = Enum.map(team_var(team), fn {k, v} -> "#{k}=#{v} " end) |> Enum.join()

    """
    #{prefix}codex \\
      -c 'otel.exporter={otlp-http={endpoint="#{url}/v1/logs",protocol="binary"}}' \\
      -c 'otel.metrics_exporter={otlp-http={endpoint="#{url}/v1/metrics",protocol="binary"}}'\
    """
  end

  defp codex_toml(url, team) do
    team_line =
      if team == "",
        do: "",
        else:
          "\n# Also set OTEL_RESOURCE_ATTRIBUTES=team.name=#{team} in the shell that starts Codex."

    """
    [otel]
    log_user_prompt = false
    exporter = { otlp-http = { endpoint = "#{url}/v1/logs", protocol = "binary" } }
    metrics_exporter = { otlp-http = { endpoint = "#{url}/v1/metrics", protocol = "binary" } }#{team_line}\
    """
  end
end
