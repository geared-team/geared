defmodule GearedWeb.ContextLive do
  @moduledoc """
  Where the money of coding sessions goes, and what fills the context: the
  spend by token type, what to change (the findings of the area with the
  savings estimates of `Geared.Analytics.Savings`), and the tools whose
  output fills the context.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Context, Savings}
  alias GearedWeb.{Answers, Leverage, PageAnswer}

  # The cost key of each token type, its token key, its label and color.
  @types [
    {"cache_read", "cache_read_tokens", "Repeated context (cache read)", "var(--tok-3)"},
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

    by_type = Analytics.cost_by_type(filters)
    type_total = by_type |> Map.values() |> Enum.sum_by(&(&1 || 0))
    read = by_type["cache_read"] || 0
    previous = PageAnswer.previous(filters, &(Analytics.cost_by_type(&1)["cache_read"] || 0))

    socket
    |> assign(
      answer: Answers.context(read, previous, type_total, range, filters),
      compared: previous != nil,
      savings: Savings.estimates(filters),
      thresholds: Savings.thresholds(),
      by_type: by_type,
      tokens: Analytics.tokens(filters),
      priced: Analytics.priced(filters),
      type_total: type_total,
      tools: Analytics.context_by_tool(filters) |> Enum.take(12)
    )
    |> Leverage.assign_findings(filters, ["/context"])
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        {if @person, do: "Context for #{@person}", else: "Context"}
        <:line>What fills the context, and what does it cost?</:line>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <PageAnswer.answer range={@range} compared={@compared}>{@answer}</PageAnswer.answer>

      <GearedWeb.ChartLinks.explore section={:context} range={@range} access={@access} />

      <.card id="by-type" title="Spend by token type">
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
          The tokens of all model requests, and the cost that the agents report, by token type.
        </p>
        <.how id="by-type-how">
          <p>
            The cost splits by token type in proportion to list prices. A request without a cost adds nothing to the cost, and the line below counts it. The savings below are an estimate at list prices, so they can show a value for these requests.
          </p>
        </.how>
        <GearedWeb.CostViz.priced id="by-type-priced" priced={@priced} class="mt-1" />
      </.card>

      <.async_result :let={findings} assign={@findings}>
        <:loading>
          <.card id="trim" title="What to change">
            <p class="py-6 text-center text-sm text-muted-foreground">Loading the findings...</p>
            <.savings savings={@savings} thresholds={@thresholds} />
          </.card>
        </:loading>
        <:failed>
          <.card id="trim" title="What to change">
            <p>Geared could not load the findings.</p>
            <.savings savings={@savings} thresholds={@thresholds} />
          </.card>
        </:failed>
        <Leverage.trim here={@range.path} findings={findings} title="What to change">
          <:detail :let={f}>
            <.saving :if={f[:savings]} rule={f.savings} thresholds={@thresholds} />
          </:detail>
          <.savings
            savings={@savings}
            thresholds={@thresholds}
            shown={for f <- findings, f[:savings], do: f.savings.id}
          />
        </Leverage.trim>
      </.async_result>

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
    </Layouts.app>
    """
  end

  attr :rule, :map, required: true, doc: "a rule of `Geared.Analytics.Savings.estimates/1`"
  attr :thresholds, :map, required: true, doc: "`Geared.Analytics.Savings.thresholds/0`"
  attr :title, :boolean, default: false

  # The saving of one rule, with its assumptions and top sessions. A
  # savings link of another page opens it (`#savings-<rule>`).
  defp saving(assigns) do
    ~H"""
    <div id={"savings-#{@rule.id}"} class="scroll-mt-24 target:bg-muted">
      <div class="flex items-baseline justify-between gap-3">
        <span :if={@title} class="text-sm">{rule_title(@rule.id)}</span>
        <span class="text-sm font-medium tabular-nums text-accent-ink">
          About {usd(@rule.usd)} in this period, an estimate at list prices
        </span>
      </div>
      <p class="text-xs text-muted-foreground">{sessions_text(@rule.sessions)}</p>
      <.how id={"savings-#{@rule.id}-how"} summary="Assumptions and sessions">
        <p>{assumptions(@rule.id, @thresholds)}</p>
        <ul :if={@rule.top != []} class="mt-2 space-y-1">
          <li :for={{session, usd} <- @rule.top} class="flex items-center gap-2">
            <.link
              navigate={~p"/sessions/#{session}"}
              class="min-w-0 flex-1 truncate font-mono hover:text-accent-ink"
            >
              {session}
            </.link>
            <span class="tabular-nums">{usd(usd)}</span>
          </li>
        </ul>
      </.how>
    </div>
    """
  end

  attr :savings, :map, required: true, doc: "`Geared.Analytics.Savings.estimates/1`"
  attr :thresholds, :map, required: true, doc: "`Geared.Analytics.Savings.thresholds/0`"
  attr :shown, :list, default: [], doc: "the rules that a finding above shows already"

  # The savings of the rules without a finding, and the total of all rules.
  defp savings(assigns) do
    assigns =
      assign(assigns, :others, Enum.reject(assigns.savings.rules, &(&1.id in assigns.shown)))

    ~H"""
    <div id="savings" class="mt-4 border-t border-border pt-4">
      <div :if={@others != []}>
        <h3 class="text-sm font-medium">
          {if @shown == [], do: "Savings", else: "Other savings"}: an estimate at list prices
        </h3>
        <p class="text-xs text-muted-foreground">
          Read the assumptions before you change how people work.
        </p>
        <ul class="mt-2 divide-y divide-border">
          <li :for={rule <- @others} class="py-2.5">
            <.saving rule={rule} thresholds={@thresholds} title />
          </li>
        </ul>
      </div>
      <p id="savings-combined" class="mt-2 text-sm">
        Together: about <span class="font-medium tabular-nums">{usd(@savings.combined)}</span>.
      </p>
      <.how id="savings-combined-how" class="mt-1">
        <p>
          The rules overlap, so the total counts each request once, at its largest estimate. Where an agent reports a cost, Geared scales the list price to that cost. These are estimates, not measured spend, and Geared never adds them to the spend totals.
        </p>
      </.how>
    </div>
    """
  end

  # A whole number with thousands separators: 200000 is "200,000".
  defp n(int), do: int |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+$)/, ",")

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
