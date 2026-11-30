defmodule GearedWeb.ContextLive do
  @moduledoc "Where the money of coding sessions goes, and what fills the context."

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Context, CostFlow, Savings}
  alias GearedWeb.{Answers, Leverage, PageAnswer}

  # The cost key of each token type, its token key, its label and color.
  @types [
    {"cache_read", "cache_read_tokens", "Context read again (cache read)", "var(--tok-3)"},
    {"cache_write", "cache_creation_tokens", "Context written (cache write)", "var(--tok-2)"},
    {"input", "input_tokens", "New input", "var(--tok-1)"},
    {"output", "output_tokens", "Output", "var(--tok-4)"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, types: @types)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    person = if params["person"] in [nil, ""], do: nil, else: params["person"]
    level = if person, do: :person, else: :team

    authorize(
      socket,
      params,
      level,
      &(&1 |> assign(person: person) |> load())
    )
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{range: range, access: access} = socket.assigns
    filters = DateRange.filters(range, access)
    range_query = DateRange.query(range)

    by_type = Analytics.cost_by_type(filters)
    threads = Analytics.cost_by_thread(filters)
    type_total = by_type |> Map.values() |> Enum.sum_by(&(&1 || 0))
    read = by_type["cache_read"] || 0
    previous = PageAnswer.previous(filters, &(Analytics.cost_by_type(&1)["cache_read"] || 0))
    flow = CostFlow.rows(filters)

    socket
    |> assign(
      answer: Answers.context(read, previous, type_total, range, filters),
      compared: previous != nil,
      threads: threads,
      thread_total: Enum.sum_by(threads, &(&1.cost || 0)),
      savings: Savings.estimates(filters),
      thresholds: Savings.thresholds(),
      by_type: by_type,
      tokens: Analytics.tokens(filters),
      priced: Analytics.priced(filters),
      type_total: type_total,
      flow_total: Enum.sum_by(flow, & &1.cost),
      waste: CostFlow.waste(flow),
      steps: CostFlow.waterfall(flow, &Filters.path(range_query, filters, "/waste", kind: &1)),
      ages: Analytics.cost_by_age(filters),
      tools: Analytics.context_by_tool(filters) |> Enum.take(12),
      skills: Analytics.skills(filters)
    )
    |> assign_async(:findings, fn ->
      {:ok, %{findings: Leverage.area_findings(filters, ["/context"], range_query)}}
    end)
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow={if @person, do: "Context · #{@person}", else: "Context"}>
        What does the money pay for?
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <PageAnswer.answer range={@range} compared={@compared}>{@answer}</PageAnswer.answer>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="by-type" title="What the money pays for">
          <div class="mb-4 flex h-4 gap-0.5 overflow-hidden rounded-sm">
            <div
              :for={{key, _, _, color} <- @types}
              title={key}
              style={"width: #{share(@by_type[key], @type_total)}%; background: #{color}"}
            />
          </div>
          <table id="tokens" class="w-full text-sm">
            <thead>
              <tr>
                <.th>Token type</.th>
                <.th numeric>Tokens</.th>
                <.th numeric>Cost</.th>
                <.th numeric>Share of cost</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={{key, tokens, label, color} <- @types}
                id={"tokens-#{key}"}
                class="border-t border-border"
              >
                <td class="py-2 pr-4 text-sm">
                  <span
                    class="mr-1.5 inline-block size-2.5 rounded-sm align-middle"
                    style={"background: #{color}"}
                  />{label}
                </td>
                <td class="py-2 pr-4 text-right tabular-nums">{compact(@tokens[tokens])}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{usd(@by_type[key])}</td>
                <td class="py-2 text-right tabular-nums">
                  {share_label(@by_type[key], @type_total)}
                </td>
              </tr>
              <tr
                :if={(@by_type["unpriced"] || 0) > 0}
                id="tokens-unpriced"
                class="border-t border-border"
              >
                <td class="py-2 pr-4 text-sm">Models without a list price</td>
                <td class="py-2 pr-4 text-right tabular-nums">–</td>
                <td class="py-2 pr-4 text-right tabular-nums">{usd(@by_type["unpriced"])}</td>
                <td class="py-2 text-right tabular-nums">
                  {share_label(@by_type["unpriced"], @type_total)}
                </td>
              </tr>
            </tbody>
          </table>
          <p class="mt-3 text-xs text-muted-foreground">
            The tokens of all model requests, and the cost that the agents report, split by token type in proportion to list prices. A request without a cost adds nothing to the cost, and the line below counts it. The savings below are an estimate at list prices, so they can show a value for these requests.
          </p>
          <GearedWeb.CostViz.priced id="by-type-priced" priced={@priced} class="mt-1" />
        </.card>

        <.card id="waterfall" title="From spend to lasting code">
          <p id="cost-waste" class="mb-3 text-sm">
            <%= if @flow_total > 0 do %>
              Spend with no lasting code:
              <span class="font-semibold tabular-nums">{usd(@waste)}</span>
              of {usd(@flow_total)}, {round(@waste / @flow_total * 100)}% of the spend.
            <% else %>
              No spend in this period.
            <% end %>
          </p>
          <table :if={@flow_total > 0} id="spend-steps" class="w-full text-sm">
            <thead>
              <tr>
                <.th>Part of the spend</.th>
                <.th numeric>Cost</.th>
                <.th numeric>Share</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={s <- @steps} id={"step-#{s.key}"} class="border-t border-border">
                <td class={["py-2 pr-4 text-sm", s.tone == :total && "font-medium"]}>
                  <.link
                    :if={s.href}
                    navigate={s.href}
                    class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {s.label}
                  </.link>
                  <span :if={!s.href}>{s.label}</span>
                </td>
                <td class="py-2 pr-4 text-right tabular-nums">{usd(s.value)}</td>
                <td class="py-2 text-right tabular-nums">{share_label(s.value, @flow_total)}</td>
              </tr>
            </tbody>
          </table>
          <p class="mt-3 text-xs text-muted-foreground">
            All agent spend of the period, followed to the code that is still in the default branch. The cost of a session is split evenly across its pull requests. Spend with no lasting code needs the intent to write code: code sessions with no commit, closed pull requests, reverted pull requests, and the lines that are no longer in the default branch 30 days after the merge. A linked part opens its sessions. These parts are measured spend. The savings below are estimates, and Geared never adds them to these numbers.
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

      <.async_result :let={findings} assign={@findings}>
        <:loading>
          <.card id="trim" title="What to change">
            <p class="py-6 text-center text-sm text-muted-foreground">Loading the findings...</p>
          </.card>
        </:loading>
        <Leverage.trim findings={findings} title="What to change" />
      </.async_result>

      <.card id="savings" title="Savings">
        <p class="text-sm">
          Estimate at list prices: what four changes would have saved in this period. Where an agent reports a cost, Geared scales the list price to that cost. Where it reports no cost, the estimate uses the list price. Each estimate comes from the data that Geared has, so read the assumptions before you change how people work.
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
              {sessions_text(rule.sessions)}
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
        <p id="savings-not-spend" class="mt-2 text-sm text-muted-foreground">
          These are estimates, not measured spend. Geared never adds them to the spend totals or to the spend with no lasting code, which counts spend that already happened.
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
          A loaded skill stays in the context, so every later request of the session pays to read it again. Claude Code reports the Skill tool. The skill name needs OTEL_LOG_TOOL_DETAILS=1.
          <.link navigate={~p"/toolset?kind=skill"} class="underline">The toolset page</.link>
          shows which skills people have installed and run, and what each skill costs.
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
end
