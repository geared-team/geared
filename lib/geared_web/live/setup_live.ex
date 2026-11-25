defmodule GearedWeb.SetupLive do
  @moduledoc "Shows the configuration that sends Claude Code and Codex telemetry to this server."

  use GearedWeb, :live_view

  alias Geared.Telemetry

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Telemetry.topic())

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

  defp load_seen(socket), do: assign(socket, seen: Telemetry.last_seen_by_agent())

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="flex items-center justify-between gap-4">
        <div>
          <h1 class="text-xl font-semibold">Connect an agent</h1>
          <p class="text-sm opacity-70 mt-1">
            Geared receives OpenTelemetry over HTTP, with protobuf or JSON. The agents send nothing until you turn telemetry on.
          </p>
        </div>
        <.link navigate={~p"/"} class="btn btn-sm btn-ghost">Dashboard</.link>
      </div>

      <section id="seen" class="rounded-xl border border-base-300 p-4">
        <h2 class="text-sm font-medium mb-2">Data received</h2>
        <ul class="text-sm space-y-1">
          <li :for={agent <- ["claude_code", "codex"]} class="flex items-center gap-2">
            <span class={[
              "inline-block size-2 rounded-full",
              if(@seen[agent], do: "bg-success", else: "bg-base-300")
            ]} />
            <span class="w-28">{agent_label(agent)}</span>
            <span class="opacity-70">
              {if @seen[agent],
                do: "last event #{Calendar.strftime(@seen[agent], "%Y-%m-%d %H:%M:%S")} UTC",
                else: "nothing yet"}
            </span>
          </li>
        </ul>
      </section>

      <section id="import" class="rounded-xl border border-base-300 p-4">
        <h2 class="text-sm font-medium">Import local history</h2>
        <p class="text-sm opacity-70 mt-1">
          Reads the Claude Code and Codex transcripts of the last 30 days on the machine that runs Geared. Geared keeps sizes, counts and command prefixes, not prompt text or tool output. Sessions that already sent telemetry are not imported again.
        </p>
        <button
          id="import-button"
          phx-click="import"
          disabled={@import != nil}
          class="btn btn-sm mt-3"
        >
          {if @import, do: "Importing…", else: "Import the last 30 days"}
        </button>
        <p :if={@import_result} id="import-result" class="text-sm mt-2">
          Imported {@import_result.rows_inserted} rows from {@import_result.sessions} sessions in {Float.round(
            @import_result.milliseconds / 1000,
            1
          )} s.
        </p>
      </section>

      <.form for={@form} id="team-form" phx-change="change" class="max-w-sm">
        <.input
          field={@form[:team]}
          label="Team name (optional)"
          placeholder="platform"
          phx-debounce="200"
        />
      </.form>

      <.snippet id="claude-session" title="Claude Code: one session">
        <:help>Run this in a terminal. Only this session sends data.</:help>
        {claude_env(@url, @team)}
      </.snippet>

      <.snippet id="claude-settings" title="Claude Code: every session on this machine">
        <:help>
          Add the <code>env</code>
          block to <code>~/.claude/settings.json</code>. This change applies to every new session.
        </:help>
        {claude_settings(@url, @team)}
      </.snippet>

      <.snippet id="claude-managed" title="Claude Code: every machine in a company">
        <:help>
          IT deploys the same <code>env</code>
          block in <code>managed-settings.json</code>:
          <code>/Library/Application Support/ClaudeCode/</code>
          on macOS, <code>/etc/claude-code/</code>
          on Linux, <code>C:\Program Files\ClaudeCode\</code>
          on Windows. A user cannot override managed settings from their own settings files.
        </:help>
        {claude_settings(@url, @team)}
      </.snippet>

      <.snippet id="codex-session" title="Codex: one run">
        <:help>Codex reads the configuration from flags, so only this run sends data.</:help>
        {codex_flags(@url, @team)}
      </.snippet>

      <.snippet id="codex-config" title="Codex: every run on this machine">
        <:help>Add this block to <code>~/.codex/config.toml</code>.</:help>
        {codex_toml(@url, @team)}
      </.snippet>

      <p class="text-xs opacity-60">
        Geared removes prompt text, model responses, tool arguments and tool output before it stores anything. Claude Code exports metrics every 60 seconds and events every 5 seconds.
      </p>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :help
  slot :inner_block, required: true

  defp snippet(assigns) do
    ~H"""
    <section id={@id} class="rounded-xl border border-base-300 p-4 min-w-0">
      <h2 class="text-sm font-medium">{@title}</h2>
      <p :for={help <- @help} class="text-sm opacity-70 mt-1">{render_slot(help)}</p>
      <pre class="mt-3 overflow-x-auto rounded-lg bg-base-200 p-3 text-xs leading-relaxed select-all"><code>{render_slot(@inner_block)}</code></pre>
    </section>
    """
  end

  defp claude_env(url, team) do
    vars = Enum.map(claude_vars(url, team), fn {k, v} -> "#{k}=#{v} \\" end)
    Enum.join(vars ++ ["claude"], "\n")
  end

  defp claude_settings(url, team) do
    Jason.encode!(%{"env" => Jason.OrderedObject.new(claude_vars(url, team))}, pretty: true)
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
