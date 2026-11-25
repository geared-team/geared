defmodule GearedWeb.DashboardLive do
  use GearedWeb, :live_view

  alias Geared.{Dashboard, Telemetry}
  alias GearedWeb.Charts

  @ranges [
    {"24h", "24 hours", 86_400, "hour"},
    {"7d", "7 days", 7 * 86_400, "day"},
    {"30d", "30 days", 30 * 86_400, "day"},
    {"all", "All time", nil, "week"}
  ]
  @token_types [
    {"input_tokens", "Input", "var(--series-1)"},
    {"output_tokens", "Output", "var(--series-2)"},
    {"cache_read_tokens", "Cache read", "var(--series-3)"},
    {"cache_creation_tokens", "Cache creation", "var(--series-4)"}
  ]
  @agents %{"claude_code" => "Claude Code", "codex" => "Codex"}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Telemetry.topic())
    {:ok, assign(socket, ranges: @ranges, token_types: @token_types)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "7d"

    {:noreply,
     socket
     |> assign(range: range, team: blank(params["team"]), agent: blank(params["agent"]))
     |> load()}
  end

  @impl true
  def handle_info({:ingested, _signal}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, seconds, bucket} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()

    since =
      if seconds,
        do: DateTime.add(now, -seconds),
        else: Dashboard.first_time() || DateTime.add(now, -30 * 86_400)

    filters = %{since: since, until: now, team: socket.assigns.team, agent: socket.assigns.agent}

    previous =
      if seconds,
        do: Dashboard.headline(%{filters | since: DateTime.add(since, -seconds), until: since})

    s = Dashboard.summary(filters)
    series = Dashboard.series(filters, bucket)
    agents = Dashboard.agents()

    assign(socket,
      teams: Dashboard.teams(),
      agents: agents,
      s: s,
      previous: previous,
      bucket: bucket,
      buckets: series.buckets,
      agent_series: Enum.map(agents, &{&1, agent_label(&1), agent_color(&1)}),
      sessions_by: values(series.rows, :sessions),
      tokens_by: values(series.rows, :tokens),
      cost_by: values(series.rows, :cost),
      token_total: s.tokens |> Map.values() |> Enum.sum(),
      tool_calls: Enum.sum_by(s.tool_results, & &1.calls),
      tool_failures: Enum.sum_by(s.tool_results, & &1.failures),
      unpriced: Enum.any?(s.models, &(is_nil(&1.cost) and &1.tokens > 0)),
      empty?: agents == []
    )
  end

  defp values(rows, key), do: Map.new(rows, &{{&1.bucket, &1.agent}, &1[key] || 0})

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div
        :if={@empty?}
        id="empty"
        class="rounded-xl border border-dashed border-base-300 p-8 text-center"
      >
        <h2 class="text-lg font-semibold">No agent data yet</h2>
        <p class="mt-2 text-sm opacity-70">
          Point Claude Code or Codex at this server. Data shows here after the first export.
        </p>
        <.link navigate={~p"/setup"} class="btn btn-sm mt-4">Connect an agent</.link>
      </div>

      <div id="filters" class="flex flex-wrap items-center gap-2 text-sm">
        <.pill
          :for={{key, label, _, _} <- @ranges}
          id={"range-#{key}"}
          active={key == @range}
          patch={~p"/?#{params(key, @agent, @team)}"}
        >
          {label}
        </.pill>
        <span :if={length(@agents) > 1} class="mx-2 opacity-30">|</span>
        <.pill
          :for={agent <- [nil | @agents]}
          :if={length(@agents) > 1}
          id={"agent-#{agent || "all"}"}
          active={agent == @agent}
          patch={~p"/?#{params(@range, agent, @team)}"}
        >
          {if agent, do: agent_label(agent), else: "All agents"}
        </.pill>
        <span :if={@teams != []} class="mx-2 opacity-30">|</span>
        <.pill
          :for={team <- [nil | @teams]}
          :if={@teams != []}
          active={team == @team}
          patch={~p"/?#{params(@range, @agent, team)}"}
        >
          {team || "All teams"}
        </.pill>
      </div>

      <section id="headline" class="grid grid-cols-2 md:grid-cols-4 gap-3">
        <.stat
          id="stat-sessions"
          label="Active sessions"
          value={int(@s.headline.sessions)}
          delta={delta(@s.headline, @previous, :sessions)}
        />
        <.stat
          id="stat-cost"
          label="Cost"
          value={usd(@s.headline.cost)}
          delta={delta(@s.headline, @previous, :cost)}
          hint={cost_hint(@s.headline)}
        />
        <.stat
          id="stat-ratio"
          label="Agent time per human hour"
          value={ratio(@s.headline.agent_seconds, @s.headline.human_seconds)}
          hint={"#{duration(@s.headline.agent_seconds)} agent, #{duration(@s.headline.human_seconds)} human"}
        />
        <.stat
          id="stat-output"
          label="Commits / PRs"
          value={"#{int(@s.headline.commits)} / #{int(@s.headline.pull_requests)}"}
          delta={delta(@s.headline, @previous, :commits)}
          hint={"+#{int(@s.measures["lines_added"])} / -#{int(@s.measures["lines_removed"])} lines"}
        />
      </section>

      <section id="trends" class="grid lg:grid-cols-3 gap-3">
        <.card id="trend-sessions" title="Sessions">
          <Charts.stacked_columns
            id="chart-sessions"
            buckets={@buckets}
            series={@agent_series}
            values={@sessions_by}
            format={&int/1}
            integer
            bucket_label={&bucket_label(&1, @bucket)}
          />
        </.card>
        <.card id="trend-tokens" title="Tokens">
          <Charts.stacked_columns
            id="chart-tokens"
            buckets={@buckets}
            series={@agent_series}
            values={@tokens_by}
            format={&compact/1}
            bucket_label={&bucket_label(&1, @bucket)}
          />
        </.card>
        <.card id="trend-cost" title="Cost">
          <Charts.stacked_columns
            id="chart-cost"
            buckets={@buckets}
            series={@agent_series}
            values={@cost_by}
            format={&usd_short/1}
            bucket_label={&bucket_label(&1, @bucket)}
          />
          <p :if={@unpriced} class="mt-2 text-xs opacity-60">
            Codex sends no cost data. Geared shows its tokens only.
          </p>
        </.card>
      </section>

      <div class="grid md:grid-cols-2 gap-3">
        <.card id="tokens" title="Tokens by type">
          <div class="flex h-2 rounded-full overflow-hidden bg-base-200 mb-4 gap-0.5">
            <div
              :for={{type, _, color} <- @token_types}
              style={"width: #{share(@s.tokens[type], @token_total)}%; background: #{color}"}
            />
          </div>
          <.rows rows={
            for {type, label, color} <- @token_types do
              {label, compact(@s.tokens[type]), "#{share(@s.tokens[type], @token_total)}%", color}
            end
          } />
        </.card>

        <.card id="models" title="Models">
          <.rows rows={
            for m <- @s.models do
              {"#{m.model || "unknown"} · #{agent_label(m.agent)}",
               if(m.cost, do: usd(m.cost), else: "not priced"), compact(m.tokens), nil}
            end
          } />
          <.empty :if={@s.models == []} />
        </.card>

        <.card id="cost-by-team" title="Cost by team">
          <.rows rows={
            for {team, cost} <- @s.cost_by_team,
                do: {team || "no team.name", usd(cost), share_label(cost, @s.headline.cost), nil}
          } />
          <.empty :if={@s.cost_by_team == []} />
        </.card>

        <.card id="decisions" title="Edit decisions">
          <.rows rows={[
            {"Accepted", int(@s.measures["edits_accepted"]), nil, nil},
            {"Rejected", int(@s.measures["edits_rejected"]), nil, nil},
            {"Accept rate",
             share_label(
               @s.measures["edits_accepted"],
               (@s.measures["edits_accepted"] || 0) + (@s.measures["edits_rejected"] || 0)
             ), nil, nil}
          ]} />
          <p class="mt-2 text-xs opacity-60">
            A signal of tool quality, not of productivity. Claude Code only.
          </p>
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
            {"Human", duration(@s.measures["human_seconds"]), nil, nil},
            {"Agent", duration(@s.measures["agent_seconds"]), nil, nil}
          ]} />
          <p class="mt-2 text-xs opacity-60">
            Claude Code reports both. Codex reports agent turn time only.
          </p>
        </.card>

        <.card id="top-sessions" title="Sessions with the highest cost">
          <dl class="text-sm divide-y divide-base-300">
            <div :for={t <- @s.top_sessions} class="flex items-center gap-2 py-1.5">
              <dt class="flex-1 truncate">
                <.link navigate={~p"/sessions/#{t.session_id}"} class="link link-hover">
                  {t.project || String.slice(t.session_id, 0, 8)}
                </.link>
                <span class="opacity-60">· {agent_label(t.agent)}</span>
              </dt>
              <dd class="w-20 text-right opacity-60 tabular-nums">{t.requests} req</dd>
              <dd class="w-24 text-right tabular-nums">
                {if t.cost, do: usd(t.cost), else: "not priced"}
              </dd>
            </div>
          </dl>
          <.empty :if={@s.top_sessions == []} />
        </.card>

        <.card id="permissions-link" title="Permission prompts">
          <p class="text-sm opacity-70">
            See which tools people approve by hand, and which allow rules would remove those prompts.
          </p>
          <.link navigate={~p"/permissions?#{params(@range, @agent, @team)}"} class="btn btn-sm mt-3">
            Open report
          </.link>
        </.card>
      </div>

      <.card id="sessions" title="Recent sessions">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead class="text-left opacity-60">
              <tr>
                <th class="py-2 pr-4 font-normal">Session</th>
                <th class="py-2 pr-4 font-normal">Agent</th>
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
                <td class="py-2 pr-4 font-mono text-xs">
                  <.link navigate={~p"/sessions/#{row.session_id}"} class="link link-hover">{String.slice(
                    row.session_id,
                    0,
                    8
                  )}</.link>
                </td>
                <td class="py-2 pr-4">{agent_label(row.agent)}</td>
                <td class="py-2 pr-4">{row.team || "–"}</td>
                <td class="py-2 pr-4">{ago(row.last_seen)}</td>
                <td class="py-2 pr-4 text-right tabular-nums">
                  {if row.cost, do: usd(row.cost), else: "–"}
                </td>
                <td class="py-2 pr-4 text-right tabular-nums">{compact(row.tokens)}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{int(row.measures["lines_added"])}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{int(row.measures["commits"])}</td>
                <td class="py-2 text-right tabular-nums">
                  {duration(row.measures["agent_seconds"])} / {duration(row.measures["human_seconds"])}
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

  attr :id, :string, default: nil
  attr :active, :boolean, required: true
  attr :patch, :string, required: true
  slot :inner_block, required: true

  defp pill(assigns) do
    ~H"""
    <.link
      id={@id}
      patch={@patch}
      class={[
        "rounded-full px-3 py-1 border transition-colors",
        if(@active,
          do: "bg-base-content text-base-100 border-base-content",
          else: "border-base-300 hover:border-base-content"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil
  attr :delta, :any, default: nil

  defp stat(assigns) do
    ~H"""
    <div id={@id} class="rounded-xl border border-base-300 p-4">
      <div class="text-xs uppercase tracking-wide opacity-60">{@label}</div>
      <div class="mt-1 flex items-baseline gap-2">
        <span class="text-2xl font-semibold tabular-nums">{@value}</span>
        <span
          :if={@delta}
          class="text-xs tabular-nums opacity-70"
          title="Change from the previous period"
        >{@delta}</span>
      </div>
      <div :if={@hint} class="mt-1 text-xs opacity-60">{@hint}</div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  defp card(assigns) do
    ~H"""
    <section id={@id} class="rounded-xl border border-base-300 p-4 min-w-0">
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
        <span :if={color} class="inline-block size-2 rounded-full" style={"background: #{color}"} />
        <dt class="flex-1 truncate">{label}</dt>
        <dd :if={extra} class="w-16 text-right opacity-60 tabular-nums">{extra}</dd>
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

  defp params(range, agent, team) do
    %{range: range, agent: agent, team: team} |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: v

  def agent_label(agent), do: Map.get(@agents, agent, agent || "unknown")
  def agent_color("claude_code"), do: "var(--series-1)"
  def agent_color("codex"), do: "var(--series-2)"
  def agent_color(_), do: "var(--series-3)"

  defp delta(_current, nil, _key), do: nil

  defp delta(current, previous, key) do
    {now, before} = {Map.fetch!(current, key) || 0, Map.fetch!(previous, key) || 0}

    cond do
      before == 0 and now == 0 -> nil
      before == 0 -> "new"
      true -> "#{if now >= before, do: "+", else: ""}#{round((now - before) / before * 100)}%"
    end
  end

  defp cost_hint(%{estimated_cost: e, cost: c, tokens: t}) when e > 0,
    do: "#{compact(t)} tokens, #{share(e, c)}% estimated from transcripts"

  defp cost_hint(headline), do: "#{compact(headline.tokens)} tokens"

  defp bucket_label(%NaiveDateTime{} = t, "hour"), do: "#{t.hour}h"
  defp bucket_label(%NaiveDateTime{} = t, _), do: Calendar.strftime(t, "%b %-d")

  defp share(_part, total) when total == nil or total == 0, do: 0
  defp share(part, total), do: Float.round(100 * (part || 0) / total, 1)

  defp share_label(part, total), do: "#{share(part, total)}%"

  defp ratio(_num, den) when den == nil or den == 0, do: "–"
  defp ratio(num, den), do: "#{Float.round((num || 0) / den, 1)}x"

  defp int(nil), do: "0"
  defp int(n), do: n |> round() |> Integer.to_string()

  defp usd(nil), do: "$0.00"
  defp usd(n), do: "$" <> :erlang.float_to_binary(n * 1.0, decimals: 2)

  defp usd_short(n) when n >= 100, do: "$#{round(n)}"

  defp usd_short(n) when n > 0 and n < 0.1,
    do: "$" <> :erlang.float_to_binary(n * 1.0, decimals: 3)

  defp usd_short(n), do: usd(n)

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
