defmodule GearedWeb.DashboardLive do
  use GearedWeb, :live_view

  alias Geared.{Dashboard, Telemetry}

  @ranges [
    {"24h", "24 hours", 86_400},
    {"7d", "7 days", 7 * 86_400},
    {"30d", "30 days", 30 * 86_400},
    {"all", "All time", nil}
  ]
  @token_types [
    {"input", "Input"},
    {"output", "Output"},
    {"cacheRead", "Cache read"},
    {"cacheCreation", "Cache creation"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Telemetry.topic())
    {:ok, assign(socket, ranges: @ranges, token_types: @token_types)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "7d"
    team = if params["team"] in [nil, ""], do: nil, else: params["team"]

    {:noreply, socket |> assign(range: range, team: team) |> load()}
  end

  @impl true
  def handle_info({:ingested, _signal}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, seconds} = List.keyfind(@ranges, socket.assigns.range, 0)

    since =
      if seconds, do: DateTime.add(DateTime.utc_now(), -seconds), else: ~U[1970-01-01 00:00:00Z]

    s = Dashboard.summary(%{since: since, team: socket.assigns.team})

    assign(socket,
      teams: Dashboard.teams(),
      s: s,
      token_total: s.tokens |> Map.values() |> Enum.sum(),
      tool_calls: Enum.sum_by(s.tool_results, & &1.calls),
      tool_failures: Enum.sum_by(s.tool_results, & &1.failures)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div id="filters" class="flex flex-wrap items-center gap-2 text-sm">
        <.link
          :for={{key, label, _} <- @ranges}
          id={"range-#{key}"}
          patch={~p"/?#{params(key, @team)}"}
          class={[
            "rounded-full px-3 py-1 border transition-colors",
            if(key == @range,
              do: "bg-base-content text-base-100 border-base-content",
              else: "border-base-300 hover:border-base-content"
            )
          ]}
        >
          {label}
        </.link>
        <span :if={@teams != []} class="mx-2 opacity-30">|</span>
        <.link
          :for={team <- [nil | @teams]}
          :if={@teams != []}
          patch={~p"/?#{params(@range, team)}"}
          class={[
            "rounded-full px-3 py-1 border transition-colors",
            if(team == @team,
              do: "bg-base-content text-base-100 border-base-content",
              else: "border-base-300 hover:border-base-content"
            )
          ]}
        >
          {team || "All teams"}
        </.link>
      </div>

      <section id="headline" class="grid grid-cols-2 md:grid-cols-4 gap-3">
        <.stat id="stat-sessions" label="Active sessions" value={int(@s.sessions)} />
        <.stat id="stat-cost" label="Cost" value={usd(@s.cost)} />
        <.stat
          id="stat-ratio"
          label="Agent time per human hour"
          value={ratio(@s.active_time["cli"], @s.active_time["user"])}
          hint={"#{duration(@s.active_time["cli"])} agent, #{duration(@s.active_time["user"])} human"}
        />
        <.stat
          id="stat-output"
          label="Commits / PRs"
          value={"#{int(@s.commits)} / #{int(@s.pull_requests)}"}
          hint={"+#{int(@s.lines["added"])} / -#{int(@s.lines["removed"])} lines"}
        />
      </section>

      <div class="grid md:grid-cols-2 gap-3">
        <.card id="tokens" title="Tokens by type">
          <div class="flex h-2 rounded-full overflow-hidden bg-base-200 mb-4">
            <div
              :for={{{type, _}, color} <- Enum.zip(@token_types, token_colors())}
              class={color}
              style={"width: #{share(@s.tokens[type], @token_total)}%"}
            />
          </div>
          <.rows rows={
            for {{type, label}, color} <- Enum.zip(@token_types, token_colors()) do
              {label, compact(@s.tokens[type]), "#{share(@s.tokens[type], @token_total)}%", color}
            end
          } />
        </.card>

        <.card id="cost-by-model" title="Cost by model">
          <.rows rows={
            for {model, cost} <- @s.cost_by_model,
                do: {model || "unknown", usd(cost), share_label(cost, @s.cost), nil}
          } />
          <.empty :if={@s.cost_by_model == []} />
        </.card>

        <.card id="cost-by-team" title="Cost by team">
          <.rows rows={
            for {team, cost} <- @s.cost_by_team,
                do: {team || "no team.name", usd(cost), share_label(cost, @s.cost), nil}
          } />
          <.empty :if={@s.cost_by_team == []} />
        </.card>

        <.card id="decisions" title="Edit decisions">
          <.rows rows={[
            {"Accepted", int(@s.decisions["accept"]), nil, nil},
            {"Rejected", int(@s.decisions["reject"]), nil, nil},
            {"Accept rate", ratio_pct(@s.decisions["accept"], @s.decisions["reject"]), nil, nil}
          ]} />
        </.card>

        <.card id="tool-errors" title="Tool errors">
          <p class="text-sm opacity-70 mb-3">
            {int(@tool_failures)} failed of {int(@tool_calls)} tool calls ({share(
              @tool_failures,
              @tool_calls
            )}%). {int(@s.api_errors)} API errors.
          </p>
          <.rows rows={
            for t <- Enum.take(Enum.filter(@s.tool_results, &(&1.failures > 0)), 8) do
              {t.tool, "#{t.failures} / #{t.calls}", "#{share(t.failures, t.calls)}%", nil}
            end
          } />
        </.card>

        <.card id="active-time" title="Active time">
          <.rows rows={[
            {"Human (user)", duration(@s.active_time["user"]), nil, nil},
            {"Agent (cli)", duration(@s.active_time["cli"]), nil, nil}
          ]} />
        </.card>
      </div>

      <.card id="sessions" title="Recent sessions">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead class="text-left opacity-60">
              <tr>
                <th class="py-2 pr-4 font-normal">Session</th>
                <th class="py-2 pr-4 font-normal">Team</th>
                <th class="py-2 pr-4 font-normal">Last seen</th>
                <th class="py-2 pr-4 font-normal text-right">Cost</th>
                <th class="py-2 pr-4 font-normal text-right">Tokens</th>
                <th class="py-2 pr-4 font-normal text-right">Lines added</th>
                <th class="py-2 pr-4 font-normal text-right">Commits</th>
                <th class="py-2 font-normal text-right">Agent / human</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @s.recent_sessions} class="border-t border-base-300">
                <td class="py-2 pr-4 font-mono text-xs">{String.slice(row.session_id, 0, 8)}</td>
                <td class="py-2 pr-4">{row.team || "–"}</td>
                <td class="py-2 pr-4">{ago(row.last_seen)}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{usd(row.cost)}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{compact(row.tokens)}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{int(row.lines_added)}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{int(row.commits)}</td>
                <td class="py-2 text-right tabular-nums">
                  {duration(row.cli_seconds)} / {duration(row.user_seconds)}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@s.recent_sessions == []} />
        </div>
      </.card>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil

  defp stat(assigns) do
    ~H"""
    <div id={@id} class="rounded-xl border border-base-300 p-4">
      <div class="text-xs uppercase tracking-wide opacity-60">{@label}</div>
      <div class="mt-1 text-2xl font-semibold tabular-nums">{@value}</div>
      <div :if={@hint} class="mt-1 text-xs opacity-60">{@hint}</div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  defp card(assigns) do
    ~H"""
    <section id={@id} class="rounded-xl border border-base-300 p-4">
      <h2 class="text-sm font-medium mb-3">{@title}</h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :rows, :list, required: true

  defp rows(assigns) do
    ~H"""
    <dl class="text-sm divide-y divide-base-300">
      <div :for={{label, value, extra, color} <- @rows} class="flex items-center gap-2 py-1.5">
        <span :if={color} class={["inline-block size-2 rounded-full", color]} />
        <dt class="flex-1 truncate">{label}</dt>
        <dd :if={extra} class="w-14 text-right opacity-60 tabular-nums">{extra}</dd>
        <dd class="w-24 text-right tabular-nums">{value}</dd>
      </div>
    </dl>
    """
  end

  defp empty(assigns) do
    ~H"""
    <p class="text-sm opacity-60 py-2">No data in this range yet.</p>
    """
  end

  defp params(range, nil), do: %{range: range}
  defp params(range, team), do: %{range: range, team: team}

  defp token_colors, do: ["bg-sky-500", "bg-emerald-500", "bg-amber-400", "bg-rose-400"]

  defp share(_part, total) when total == nil or total == 0, do: 0
  defp share(part, total), do: Float.round(100 * (part || 0) / total, 1)

  defp share_label(part, total), do: "#{share(part, total)}%"

  defp ratio(_num, den) when den == nil or den == 0, do: "–"
  defp ratio(num, den), do: "#{Float.round((num || 0) / den, 1)}x"

  defp ratio_pct(accept, reject), do: share_label(accept, (accept || 0) + (reject || 0))

  defp int(nil), do: "0"
  defp int(n), do: n |> round() |> Integer.to_string()

  defp usd(nil), do: "$0.00"
  defp usd(n), do: "$" <> :erlang.float_to_binary(n * 1.0, decimals: 2)

  defp duration(nil), do: "0 s"
  defp duration(seconds) when seconds < 60, do: "#{Float.round(seconds * 1.0, 1)} s"
  defp duration(seconds) when seconds < 3600, do: "#{round(seconds / 60)} min"
  defp duration(seconds), do: "#{Float.round(seconds / 3600, 1)} h"

  defp compact(nil), do: "0"
  defp compact(n) when n >= 1_000_000_000, do: "#{Float.round(n / 1_000_000_000, 1)}B"
  defp compact(n) when n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)}M"
  defp compact(n) when n >= 1_000, do: "#{Float.round(n / 1_000, 1)}k"
  defp compact(n), do: int(n)

  defp ago(time) do
    seconds = DateTime.diff(DateTime.utc_now(), time)

    cond do
      seconds < 60 -> "just now"
      seconds < 3600 -> "#{div(seconds, 60)} min ago"
      seconds < 86_400 -> "#{div(seconds, 3600)} h ago"
      true -> "#{div(seconds, 86_400)} d ago"
    end
  end
end
