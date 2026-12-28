defmodule GearedWeb.DeviceDiagnostics do
  use GearedWeb, :html

  alias Geared.Analytics.Health
  alias Geared.Operations

  attr :id, :string, required: true
  attr :devices, :list, required: true
  attr :cli_version, :string, required: true
  attr :personal, :boolean, default: false
  attr :show_queue, :boolean, default: false
  attr :setup, :boolean, default: false

  def panel(assigns) do
    ~H"""
    <.card id={@id} title="Machine diagnostics">
      <div class="space-y-2 text-sm text-muted-foreground">
        <p :if={@setup}>
          Up to three recent reports {if @personal,
            do: "for your account",
            else: "across all machines"} in the last 30 days.
          <.link navigate={~p"/data-health#health-devices"} class="underline">See all in Data health</.link>
        </p>
        <p :if={@devices == []}>
          No machine details match this view. Run <code>geared doctor</code>
          on the machine and start a new session.
        </p>
        <p :if={@devices != []}>
          Only an installation ID identifies a client. Machines can share a host name.
          <span :if={@cli_version}>Bundled CLI version {@cli_version}.</span>
        </p>
      </div>
      <article
        :for={device <- @devices}
        data-installation={device.id}
        class="mt-3 grid min-w-0 gap-2 border-t border-border pt-3 text-sm wrap-anywhere lg:grid-cols-[2fr_2fr_3fr]"
      >
        <div class="min-w-0">
          <h3 class="font-semibold">
            {device.hostname || "Unnamed host"} · {agent_label(device.agent)}
          </h3>
          <code class="text-xs text-muted-foreground">{device.id || "Host name only"}</code>
        </div>
        <div>
          <p class="font-medium">
            {if device.source == "hook", do: "Hook", else: "OpenTelemetry"}
            <span :if={device.id}> · CLI {device.version || "version unknown"}</span>
          </p>
          <dl class="text-xs tabular-nums text-muted-foreground">
            <div :for={
              {label, time} <- [{"Last event", device.time}, {"Last received", device.received}]
            }>
              <dt class="inline">{label}</dt>
              <dd class="inline">{timestamp(time)}</dd>
            </div>
          </dl>
          <span class="text-xs text-muted-foreground">
            Received {ago(DateTime.from_naive!(device.received, "Etc/UTC"))}
          </span>
        </div>
        <div class="space-y-1">
          <p :if={@show_queue && device.snapshot}>{queue_summary(device.snapshot)}</p>
          <p :if={device.error}>
            Last reported error <strong>{device.error}</strong>
            at {timestamp(device.error_at)}. {error_action(device.error)}
          </p>
          <p :if={gap = time_gap(device)}>{gap}</p>
          <p :if={device.source == "hook"}>{version_action(device, @cli_version)}</p>
          <p :if={signal = missing_signal(device)}>
            The latest session in this period has no {if signal == :hook,
              do: "hook",
              else: "OpenTelemetry"} data.
            <.link navigate={"/setup/more##{Health.section(signal, device.agent)}"} class="underline">
              Check {agent_label(device.agent)} settings
            </.link>
          </p>
        </div>
      </article>
      <p :if={@devices != []} class="mt-3 text-xs text-muted-foreground">
        Times use UTC. The latest receipt can refer to an earlier event. The CLI reports past errors when it reconnects.
        Run <code>geared status</code> on the machine to check the current queue.
      </p>
    </.card>
    """
  end

  def queue_summary(%{"pending" => pending, "failed" => failed, "age_ms" => age}) do
    oldest =
      cond do
        is_nil(age) -> "unknown"
        age < 1000 -> "under 1 s"
        age < 60_000 -> "#{div(age, 1000)} s"
        age < 3_600_000 -> "#{div(age, 60_000)} min"
        true -> "#{div(age, 3_600_000)} h"
      end

    "Before sending this batch, the CLI had #{pending} pending and #{failed} failed. Oldest pending event age was #{oldest}."
  end

  defp timestamp(time), do: Calendar.strftime(time, "%Y-%m-%d %H:%M:%S")

  defp missing_signal(%{paired?: true}), do: nil

  defp missing_signal(device) do
    signal = if device.source == "hook", do: :otel, else: :hook
    if Health.supports?(device.agent, signal), do: signal
  end

  defp time_gap(device) do
    minutes = NaiveDateTime.diff(device.received, device.time, :minute)

    cond do
      minutes >= 5 ->
        "The last receipt was #{minutes} min after the latest event. Check the connection and machine clock."

      minutes <= -5 ->
        "The latest event time was #{-minutes} min after the last receipt. Check both clocks."

      true ->
        nil
    end
  end

  defp version_action(%{id: nil}, _), do: "No installation ID. Check the hook with geared doctor."
  defp version_action(%{version: nil}, _), do: "Run geared status on the machine."
  defp version_action(_, nil), do: "No bundled CLI for comparison."

  defp version_action(device, bundled) do
    case Operations.compare_versions(device.version, bundled) do
      :lt -> "Older than the bundled CLI. Run geared update and restart the agent."
      :eq -> "Matches the bundled CLI."
      :gt -> "Newer than the bundled CLI."
      :unknown -> "Cannot compare versions. Run geared status."
    end
  end

  defp error_action(code) when code in ["HTTP 401", "HTTP 403"], do: "Check the ingest token."
  defp error_action("HTTP 429"), do: "Check the server rate limit."
  defp error_action("HTTP 5" <> _), do: "Check server health."

  defp error_action(code) when code in ["network", "timeout"],
    do: "Check the connection to the server."

  defp error_action(_), do: "Run geared doctor to check the destination and credentials."
end
