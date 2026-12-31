defmodule GearedWeb.TokenUsageLive do
  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics.TokenUsage

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, fn socket ->
      filters = DateRange.filters(socket.assigns.range, socket.assigns.access)

      assign_async(
        socket,
        :usage,
        Geared.Tenant.wrap(fn ->
          {:ok, %{usage: TokenUsage.report(filters)}}
        end),
        reset: true
      )
    end)
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Speed and cache
        <:actions>
          <.button
            id="back-to-cost"
            navigate={Filters.path(@range, @access, "/spend")}
            variant="outline"
          >Token cost</.button>
        </:actions>
      </.page_header>
      <Filters.bar range={@range} access={@access} teams={@known_teams} />
      <.async_result :let={usage} assign={@usage}>
        <:loading>Reading model requests…</:loading>
        <:failed>Geared could not load the requests. Try a shorter date range.</:failed>
        <p id="usage-scope" class="text-sm text-muted-foreground">
          {grouped(usage.total.requests)} retained model requests.
          <span :if={usage.raw_days}>Geared keeps request details for {usage.raw_days} days.</span>
          Token cost can include older records.
        </p>
        <.empty :if={usage.total.requests == 0}>
          No retained model requests match these filters.
        </.empty>
        <.report :if={usage.total.requests > 0} usage={usage} total={usage.total} />
      </.async_result>
    </Layouts.app>
    """
  end

  defp report(assigns) do
    ~H"""
    <.card id="speed-cost" title="Cost by speed">
      <div class="overflow-x-auto">
        <table class="w-full text-sm tabular-nums text-right [&_td:not(:last-child)]:pr-4 max-sm:[&_:is(th,td):nth-child(2)]:hidden max-sm:[&_:is(th,td):nth-child(3)]:hidden">
          <thead>
            <tr>
              <.th>Speed</.th>
              <.th numeric>Requests</.th>
              <.th numeric>Tokens</.th>
              <.th numeric>Token cost, USD</.th>
              <.th numeric>Extra vs. Standard, USD</.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @usage.by_speed} id={"speed-#{row.key}"} class="border-t border-border">
              <th scope="row" class="py-3 pr-3 text-left font-medium">
                <GearedWeb.CostViz.speed value={row.key} />
                <span :if={row.key == "unknown"}>Not reported</span>
                <span class="mt-1 block text-xs font-normal text-muted-foreground sm:hidden">
                  {grouped(row.requests)} {if row.requests == 1, do: "request", else: "requests"}<br />
                  {grouped(row.tokens)} tokens
                </span>
              </th>
              <td>{grouped(row.requests)}</td>
              <td>{grouped(row.tokens)}</td>
              <td>
                {if row.priced > 0 and row.priced < row.requests, do: "At least "}{usd(row.cost)}
              </td>
              <td>{amount(row.standard_delta)}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <p class="mt-3 text-sm text-muted-foreground">
        <strong :if={@total.comparable > 0} id="speed-premium" class="text-foreground">
          {usd(@total.standard_delta)} extra at list prices.
        </strong>
        Geared compared {grouped(@total.comparable)} of {grouped(@total.requests)} requests with Standard for the same model and tokens.
        The comparison requires a reported speed and both prices.
      </p>
    </.card>
    <div class="grid gap-4 lg:grid-cols-2">
      <.card id="cache-cost" title="Cache savings">
        <dl class="divide-y divide-border text-sm">
          <.usage_stat label="Tokens read" value={grouped(@total.cache_read_tokens)} />
          <.usage_stat label="Tokens written" value={grouped(@total.cache_write_tokens)} />
          <.usage_stat
            label="Share of input from cache"
            value={
              read_share(
                @total.cache_read_tokens,
                @total.input_tokens + @total.cache_read_tokens + @total.cache_write_tokens
              )
            }
          />
          <.usage_stat
            :for={row <- @usage.by_ttl}
            label={
              Map.fetch!(
                %{
                  "5m" => "5-minute writes",
                  "1h" => "1-hour writes",
                  "unknown" => "Writes with unknown duration"
                },
                row.key
              )
            }
            value={"#{grouped(row.cache_write_tokens)} tokens"}
          />
          <.usage_stat label="Savings on reads" value={amount(@total.read_savings)} />
          <.usage_stat label="Extra cost of writes" value={amount(@total.write_premium)} />
          <.usage_stat label="Net savings, USD" value={amount(@total.net_savings)} />
        </dl>
        <p class="mt-3 text-sm text-muted-foreground">
          Geared compared {grouped(@total.cache_priced)} requests with uncached input at the same speed and context length. Negative savings mean writes cost more than reads saved.
        </p>
      </.card>
      <.card id="request-coverage" title="Telemetry coverage">
        <dl class="divide-y divide-border text-sm">
          <.usage_stat
            label="Requests with a model"
            value={coverage(@usage.by_model, @total.requests, :requests)}
          />
          <.usage_stat
            label="Requests with a speed"
            value={fraction(@total.speed_known, @total.requests)}
          />
          <.usage_stat
            label="Requests with a session plan"
            value={coverage(@usage.by_plan, @total.requests, :requests)}
          />
          <.usage_stat label="Requests with a cost" value={fraction(@total.priced, @total.requests)} />
          <.usage_stat
            label="Write tokens with a cache duration"
            value={coverage(@usage.by_ttl, @total.cache_write_tokens, :cache_write_tokens)}
          />
        </dl>
        <p class="mt-3 text-sm text-muted-foreground">
          Missing speeds use Standard prices when available. Missing cache durations use 5 minutes for Claude and 30 minutes for supported Codex models.
        </p>
      </.card>
    </div>
    """
  end

  defp usage_stat(assigns) do
    ~H"""
    <div class="flex items-baseline justify-between gap-4 py-2">
      <dt class="text-muted-foreground">{@label}</dt>
      <dd class="text-right font-medium tabular-nums">{@value}</dd>
    </div>
    """
  end

  defp amount(nil), do: "–"
  defp amount(value), do: usd(value)
  defp read_share(_, 0), do: "–"
  defp read_share(n, d), do: "#{Float.round(100 * n / d, 1)}%"
  defp fraction(_, 0), do: "–"
  defp fraction(n, d), do: "#{grouped(n)} of #{grouped(d)}"

  defp coverage(rows, total, field) do
    missing = Enum.find_value(rows, 0, fn row -> if row.key == "unknown", do: row[field] end)
    fraction(total - missing, total)
  end
end
