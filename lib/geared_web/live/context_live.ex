defmodule GearedWeb.ContextLive do
  @moduledoc "Where the money of coding sessions goes, and what fills the context."

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Context, Savings}

  # The ranges of the home page (7d, 30d, all) and the person page (7d,
  # 14d, 30d), so a trim finding links to the same period.
  @ranges [
    {"7d", "7 days", 7},
    {"14d", "14 days", 14},
    {"30d", "30 days", 30},
    {"all", "All time", nil}
  ]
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

    since =
      if days,
        do: DateTime.add(now, -days * 86_400),
        else: Analytics.first_time() || DateTime.add(now, -30 * 86_400)

    filters = Map.merge(socket.assigns.access, %{since: since, until: now})

    by_type = Analytics.cost_by_type(filters)
    threads = Analytics.cost_by_thread(filters)

    assign(socket,
      withheld: Geared.Analytics.Privacy.withheld?(filters),
      threads: threads,
      thread_total: Enum.sum_by(threads, & &1.cost),
      savings: Savings.estimates(filters),
      thresholds: Savings.thresholds(),
      by_type: by_type,
      type_total: by_type |> Map.values() |> Enum.sum(),
      ages: Analytics.cost_by_age(filters),
      tools: Analytics.context_by_tool(filters) |> Enum.take(12),
      skills: Analytics.skills(filters),
      teams: Analytics.teams(socket.assigns.current_scope.teams)
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)
  def render(%{withheld: true} = assigns), do: Layouts.withheld(assigns, "/context")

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
            <tbody class="text-xs">
              <tr :for={a <- @ages} class="border-t border-border">
                <td class="py-2.5 pr-4 text-sm">{a.label}</td>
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

        <.card id="by-thread" title="Main thread, subagents and overhead">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Thread</.th>
                <.th numeric>Requests</.th>
                <.th numeric>Cost</.th>
                <.th numeric>Share</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={t <- @threads}
                id={"thread-#{t.thread}-#{t.type}"}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4 text-sm">{thread_label(t)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{t.requests}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">{usd(t.cost)}</td>
                <td class="py-2.5 text-right tabular-nums">
                  {share_label(t.cost, @thread_total)}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@threads == []} />
          <p class="mt-3 text-xs text-muted-foreground">
            A subagent is an agent that the main agent starts for a part of the work. Overhead requests are the requests that Claude Code makes for itself, such as the session title and prompt suggestions.
          </p>
        </.card>
      </div>

      <.card id="savings" title="Savings">
        <p class="text-sm">
          What four changes would have saved in this period, at list prices scaled to the reported cost. Each estimate comes from the data that Geared has, so read the assumptions before you change how people work.
        </p>
        <div class="mt-4 grid gap-3 lg:grid-cols-2">
          <div
            :for={rule <- @savings.rules}
            id={"savings-#{rule.id}"}
            class="flex min-w-0 scroll-mt-24 flex-col rounded-xl border border-border p-4 target:border-accent-ink"
          >
            <div class="flex items-baseline justify-between gap-3">
              <h3 class="font-medium">{rule_title(rule.id)}</h3>
              <span class="text-2xl font-bold">
                {usd(rule.usd)}
              </span>
            </div>
            <p class="mt-1 text-xs text-muted-foreground">
              {rule.sessions} {if rule.sessions == 1, do: "session", else: "sessions"}
            </p>
            <p class="mt-3 text-sm text-muted-foreground">{assumptions(rule.id, @thresholds)}</p>
            <ul :if={rule.top != []} class="mt-3 divide-y divide-border text-sm">
              <li :for={{session, usd} <- rule.top} class="flex items-center gap-2 py-1.5">
                <.link
                  navigate={~p"/sessions/#{session}"}
                  class="min-w-0 flex-1 truncate font-mono text-xs hover:text-accent-ink"
                >
                  {session}
                </.link>
                <span class="text-xs tabular-nums">{usd(usd)}</span>
              </li>
            </ul>
          </div>
        </div>
        <p id="savings-combined" class="mt-4 text-sm">
          Together: about <span class="font-medium tabular-nums">{usd(@savings.combined)}</span>.
          <span class="text-muted-foreground">
            The rules overlap: the same request can count in two rules, so do not add them. The total counts each request once, at its largest estimate.
          </span>
        </p>
      </.card>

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
            <tbody class="text-xs">
              <tr :for={t <- @tools} class="border-t border-border">
                <td class="py-2.5 pr-4 text-sm">{t.tool || "unknown tool"}</td>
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
            <tbody class="text-xs">
              <tr :for={s <- @skills} class="border-t border-border">
                <td class="py-2.5 pr-4 text-sm">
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
          A loaded skill stays in the context, so every later request of the session pays to read it again. Claude Code reports the Skill tool. The skill name needs OTEL_LOG_TOOL_DETAILS=1. The Geared client sends only the names of the installed skills, not their size, so the estimate cannot use them.
          <.link navigate={~p"/skills"} class="underline">The skills page</.link>
          shows which skills people have installed and run.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  # A whole number with thousands separators: 200000 is "200,000".
  defp n(int), do: int |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+$)/, ",")

  defp thread_label(%{thread: "main"}), do: "Main thread"
  defp thread_label(%{thread: "overhead"}), do: "Overhead"
  defp thread_label(%{thread: "subagent", type: nil}), do: "Subagent, type unknown"
  defp thread_label(%{thread: "subagent", type: type}), do: "Subagent: #{type}"

  defp rule_title(:model), do: "Small work on expensive models"
  defp rule_title(:long), do: "A new session after a long context"
  defp rule_title(:skills), do: "Skills that stay in the context"
  defp rule_title(:outputs), do: "Large tool outputs"

  defp assumptions(:model, t) do
    "A session is small when it has at most #{n(t.small_output_tokens)} output tokens and #{t.small_tool_calls} tool calls, and lasts at most #{t.small_minutes} minutes. Geared prices the same tokens at the list price of a cheaper model of the same vendor. The cheaper model can need more turns, so this is an upper bound."
  end

  defp assumptions(:long, t) do
    "When the context of a request passes #{n(t.long_context)} tokens, Geared assumes that the person starts a new session. The new session has #{n(t.start_tokens + t.summary_tokens)} tokens: #{n(t.start_tokens)} for the system prompt, tools and project files, and a #{n(t.summary_tokens)}-token summary. Each later request reads less context again. The cost to write the summary and the new context comes off. Geared counts one new session only, so the estimate is low for very long sessions. On models with a context window of 1,000,000 tokens, most requests pass the limit, so the estimate is large."
  end

  defp assumptions(:skills, _t) do
    "Geared cannot tell if a session used a skill, so this is the cost to carry each loaded skill. Each later request reads the skill again, until a request has a smaller context (a subagent or a compacted session). Claude Code reports the size of the Skill tool result, not the size of the skill text, so on Claude Code data this estimate is almost zero."
  end

  defp assumptions(:outputs, t) do
    "A tool output is large at #{div(t.large_output_bytes, 1000)} KB (#{n(div(t.large_output_bytes, Context.bytes_per_token()))} tokens) or more. Geared assumes that a subagent reads the output and returns a #{n(t.kept_tokens)}-token answer. Each later request reads the rest again, until a request has a smaller context. Claude Code sends subagent requests with the session ID of the parent, so an output that a subagent read can count for the main session too."
  end

  defp params(range, team, person),
    do: %{range: range, team: team, person: person} |> Map.reject(fn {_, v} -> is_nil(v) end)
end
