defmodule GearedWeb.ConfigsLive do
  @moduledoc "Compares sessions by the configuration that the agent started with."

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"90d", "90 days", 90}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    authorize(socket, params, :team, &(&1 |> assign(range: range) |> load()))
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()

    filters =
      Map.merge(socket.assigns.access, %{since: DateTime.add(now, -days * 86_400), until: now})

    assign(socket,
      withheld: Geared.Analytics.Privacy.withheld?(filters),
      configs: Analytics.configs(filters),
      min: Geared.Analytics.Configs.min_sessions()
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)
  def render(%{withheld: true} = assigns), do: Layouts.withheld(assigns, "/configs")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Configurations">
        Did the change pay off?
        <:subtitle>
          The hook sends hashes of CLAUDE.md and AGENTS.md and the names of the installed skills when a session starts. Sessions with the same files form a group, so you can compare a group before and after a change.
        </:subtitle>
      </.page_header>

      <div>
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/configs?#{%{range: key}}"}
          >
            {label}
          </.pill>
        </.pill_group>
      </div>

      <.card id="configs" title="Configurations">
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
            <tbody class="text-xs">
              <tr :for={c <- @configs} class="border-t border-border">
                <td class="py-2.5 pr-4">{c.fingerprint}</td>
                <td class="py-2.5 pr-4 text-xs text-muted-foreground">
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
