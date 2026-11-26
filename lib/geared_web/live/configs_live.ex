defmodule GearedWeb.ConfigsLive do
  @moduledoc "Compares sessions by the configuration that the agent started with."

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket), do: authorize(socket, params, :team, &load/1)

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    now = DateTime.utc_now()

    assign(socket,
      configs:
        Analytics.configs(
          Map.merge(socket.assigns.access, %{since: DateTime.add(now, -90 * 86_400), until: now})
        ),
      min: Geared.Analytics.Configs.min_sessions()
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Configurations">
        Did the change pay off?
        <:subtitle>
          The hook sends hashes of CLAUDE.md, AGENTS.md and the skills when a session starts. Sessions with the same files form a group, so you can compare a group before and after a change.
        </:subtitle>
      </.page_header>

      <.card id="configs" title="Configurations, last 90 days">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Fingerprint</.th>
                <.th>Files</.th>
                <.th>First seen</.th>
                <.th numeric>Sessions</.th>
                <.th numeric>Spend per session</.th>
                <.th numeric>Merged changes</.th>
                <.th numeric>Spend per change</.th>
                <.th numeric>Survival</.th>
              </tr>
            </thead>
            <tbody class="font-mono text-xs">
              <tr :for={c <- @configs} class="border-t border-border">
                <td class="py-2.5 pr-4">{c.fingerprint}</td>
                <td class="py-2.5 pr-4 font-sans text-xs text-muted-foreground">
                  {c.parts |> Map.keys() |> Enum.sort() |> Enum.join(", ")}
                </td>
                <td class="py-2.5 pr-4 text-muted-foreground">{ago(c.first_seen)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{c.sessions}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{money(c.spend_per_session, c)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{c.merged}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{money(c.spend_per_change, c)}</td>
                <td class="py-2.5 text-right tabular-nums">
                  {if c.survival, do: "#{round(c.survival * 100)}%", else: dash(c)}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@configs == []}>
            No configuration yet. The SessionStart hook from the setup page sends it.
          </.empty>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          A group shows numbers only with at least {@min} sessions. The kind of task explains much of a difference, so compare groups of the same team and repository.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp money(nil, c), do: dash(c)
  defp money(v, _c), do: usd(v)

  defp dash(%{enough?: false}), do: "too few"
  defp dash(_c), do: "–"
end
