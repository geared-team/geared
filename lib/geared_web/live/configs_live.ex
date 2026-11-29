defmodule GearedWeb.ConfigsLive do
  @moduledoc "Compares sessions by the configuration that the agent started with."

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)

    configs = Analytics.configs(filters)

    assign(socket,
      configs: configs,
      gap: if(configs == [], do: Geared.Analytics.Health.gap(filters, :config)),
      min: Geared.Analytics.Configs.min_sessions(),
      synced: GearedWeb.Freshness.pull_requests()
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Configurations">
        Did the change pay off?
        <:subtitle>
          The hook sends hashes of CLAUDE.md and AGENTS.md and the names of the installed skills when a session starts. Sessions with the same files form a group, so you can compare a group before and after a change.
        </:subtitle>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <.card id="configs" title="Configurations" synced={@synced}>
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
                <.th numeric>Spend per merged pull request (variant)</.th>
                <.th numeric>Survival</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={c <- @configs} id={"config-#{c.fingerprint}"} class="border-t border-border">
                <td class="py-2.5 pr-4">
                  {c.fingerprint}
                  <.low_confidence
                    :if={c.sessions < @min}
                    id={"config-#{c.fingerprint}-low-confidence"}
                    n={c.sessions}
                    unit="sessions"
                  />
                </td>
                <td class="py-2.5 pr-4 text-xs text-muted-foreground">
                  {c.parts |> Map.keys() |> Enum.sort() |> Enum.join(", ")}
                </td>
                <td class="py-2.5 pr-4 text-muted-foreground">{ago(c.first_seen)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  <.link
                    id={"config-#{c.fingerprint}-sessions"}
                    navigate={Filters.path(@range, @access, "/sessions", config: c.fingerprint)}
                    class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {c.sessions}
                  </.link>
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{money(c.spend_per_session)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{c.merged}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{money(c.spend_per_change)}</td>
                <td class="py-2.5 text-right tabular-nums">
                  {if c.survival, do: "#{round(c.survival * 100)}%", else: "–"}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@configs == []}>
            No configuration yet. The SessionStart hook from the setup page sends it.
          </.empty>
          <GearedWeb.HealthLive.gap id="configs-gap" signal={:config} gap={@gap} />
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          A group with fewer than {@min} sessions is low confidence. The kind of task explains much of a difference, so compare groups of the same team and repository.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp money(nil), do: "–"
  defp money(v), do: usd(v)
end
