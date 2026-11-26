defmodule GearedWeb.ContextLive do
  @moduledoc "Where the money of coding sessions goes, and what fills the context."

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.Context

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}]
  @types [
    {"cache_read", "Context read again (cache read)", "var(--tok-3)"},
    {"cache_write", "Context written (cache write)", "var(--tok-2)"},
    {"input", "New input", "var(--tok-1)"},
    {"output", "Output", "var(--tok-4)"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges, types: @types)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    team = if params["team"] in [nil, ""], do: nil, else: params["team"]
    person = if params["person"] in [nil, ""], do: nil, else: params["person"]
    level = if person, do: :person, else: :team

    authorize(
      socket,
      params,
      level,
      &(&1 |> assign(range: range, team: team, person: person) |> load())
    )
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()

    filters =
      Map.merge(socket.assigns.access, %{since: DateTime.add(now, -days * 86_400), until: now})

    by_type = Analytics.cost_by_type(filters)

    assign(socket,
      by_type: by_type,
      type_total: by_type |> Map.values() |> Enum.sum(),
      ages: Analytics.cost_by_age(filters),
      tools: Analytics.context_by_tool(filters) |> Enum.take(12),
      skills: Analytics.skills(filters),
      teams: Analytics.teams(socket.assigns.current_scope.teams)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow={
        if @person, do: "Context and cost · #{@person}", else: "Context and cost"
      }>
        Where the money goes
        <:subtitle>
          Most of the cost of a coding session is context that the model reads again on every turn. This page shows what the money pays for, how cost grows as a session gets older, and what fills the context.
        </:subtitle>
      </.page_header>

      <div class="flex flex-wrap items-center gap-2">
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/context?#{params(key, @team, @person)}"}
          >
            {label}
          </.pill>
        </.pill_group>
        <.pill_group :if={@teams != []}>
          <.pill
            :for={team <- [nil | @teams]}
            active={team == @team}
            patch={~p"/context?#{params(@range, team, nil)}"}
          >
            {team || "All teams"}
          </.pill>
        </.pill_group>
      </div>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="by-type" title="What the money pays for">
          <div class="mb-4 flex h-4 gap-0.5 overflow-hidden rounded-sm">
            <div
              :for={{key, _, color} <- @types}
              title={key}
              style={"width: #{share(@by_type[key], @type_total)}%; background: #{color}"}
            />
          </div>
          <.rows rows={
            for {key, label, color} <- @types do
              {label, usd(@by_type[key]), share_label(@by_type[key], @type_total), color}
            end ++
              if(@by_type["unpriced"] > 0,
                do: [
                  {"Models without a list price", usd(@by_type["unpriced"]),
                   share_label(@by_type["unpriced"], @type_total), nil}
                ],
                else: []
              )
          } />
          <p class="mt-3 text-xs text-muted-foreground">
            The cost that the agents report, split by token type in proportion to list prices.
          </p>
        </.card>

        <.card id="by-age" title="Cost per request by session age">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Session age</.th>
                <.th numeric>Requests</.th>
                <.th numeric>Cost per request</.th>
                <.th numeric>Context per request</.th>
              </tr>
            </thead>
            <tbody class="font-mono text-xs">
              <tr :for={a <- @ages} class="border-t border-border">
                <td class="py-2.5 pr-4 font-sans text-sm">{a.label}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{a.requests}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {if a.cost_per_request,
                    do: "$" <> :erlang.float_to_binary(a.cost_per_request, decimals: 3),
                    else: "–"}
                </td>
                <td class="py-2.5 text-right tabular-nums">
                  {if a.context_per_request, do: "#{compact(a.context_per_request)} tokens", else: "–"}
                </td>
              </tr>
            </tbody>
          </table>
          <p class="mt-3 text-xs text-muted-foreground">
            Requests later in a session read more context, so they cost more. Context is the cache read tokens of each request.
          </p>
        </.card>
      </div>

      <.card id="by-tool" title="What fills the context">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Tool</.th>
                <.th numeric>Calls</.th>
                <.th numeric>Added to context</.th>
                <.th numeric>Per call</.th>
                <.th>Share</.th>
              </tr>
            </thead>
            <tbody class="font-mono text-xs">
              <tr :for={t <- @tools} class="border-t border-border">
                <td class="py-2.5 pr-4 font-sans text-sm">{t.tool || "unknown tool"}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{t.calls}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{compact(t.tokens)} tokens</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {compact(div(t.per_call, Context.bytes_per_token()))} tokens
                </td>
                <td class="w-48 py-2.5">
                  <div class="h-2 rounded-sm bg-muted">
                    <div
                      class="h-full rounded-sm bg-accent-ink"
                      style={"width: #{round((t.share || 0) * 100)}%"}
                    />
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@tools == []}>
            No tool sizes yet. The hook from the setup page measures them for every agent.
          </.empty>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          The output of each tool call enters the context and stays until the agent compacts it. Tokens are estimated as {Context.bytes_per_token()} bytes each.
        </p>
      </.card>

      <.card id="skills" title="Skills">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Skill</.th>
                <.th numeric>Loads</.th>
                <.th numeric>Sessions</.th>
                <.th numeric>Tokens per load</.th>
              </tr>
            </thead>
            <tbody class="font-mono text-xs">
              <tr :for={s <- @skills} class="border-t border-border">
                <td class="py-2.5 pr-4 font-sans text-sm">
                  {s.skill || "skill with no name in the data"}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{s.loads}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{s.sessions}</td>
                <td class="py-2.5 text-right tabular-nums">{compact(s.tokens_per_load)}</td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@skills == []}>No skill loads in this period.</.empty>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          A loaded skill stays in the context, so every later request of the session pays to read it again. Claude Code reports the Skill tool. The skill name needs OTEL_LOG_TOOL_DETAILS=1.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp params(range, team, person),
    do: %{range: range, team: team, person: person} |> Map.reject(fn {_, v} -> is_nil(v) end)
end
