defmodule GearedWeb.ProviderCostsLive do
  use GearedWeb, :live_view

  alias Geared.Integrations

  @impl true
  def mount(_params, _session, socket) do
    if socket.assigns.current_scope.user && Geared.Tenant.id() != :demo do
      {:ok, socket}
    else
      {:ok, redirect(socket, to: ~p"/spend")}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    today = Date.utc_today()

    first =
      case parse_month(params["month"]) do
        {:ok, date} when date.year >= 2020 ->
          if Date.after?(date, today), do: Date.beginning_of_month(today), else: date

        _ ->
          Date.beginning_of_month(today)
      end

    last = Enum.min([Date.add(today, -1), Date.end_of_month(first)], Date)
    actor = socket.assigns.current_scope.user

    socket =
      assign(socket, first: first, last: last, today: today, providers: Integrations.providers())

    socket =
      Enum.reduce(Integrations.providers(), socket, fn {provider, _}, socket ->
        assign_async(
          socket,
          provider,
          Geared.Tenant.wrap(fn ->
            result =
              case if(Date.before?(last, first),
                     do: {:ok, []},
                     else: Integrations.cost_report(actor, provider, first, last)
                   ) do
                {:ok, []} -> :empty
                {:ok, rows} -> summarize(rows)
                {:error, reason} -> reason
              end

            {:ok, %{provider => result}}
          end),
          reset: true
        )
      end)

    {:noreply, socket}
  end

  defp summarize(rows) do
    rows |> Enum.group_by(& &1.unit) |> Enum.map(fn {unit, group} -> {unit, totals(group)} end)
  end

  defp display(:usd, amount), do: usd(amount) <> " USD"

  defp display(:credits, amount),
    do: Decimal.to_string(Decimal.normalize(amount), :normal) <> " credits"

  defp totals(rows) do
    totals =
      Enum.reduce(rows, %{}, fn row, totals ->
        Map.update(totals, row.category, row.amount, &Decimal.add(&1, row.amount))
      end)

    %{
      total: Enum.reduce(Map.values(totals), Decimal.new(0), &Decimal.add/2),
      categories: Enum.sort_by(totals, &elem(&1, 1), {:desc, Decimal})
    }
  end

  defp parse_month(month) when is_binary(month), do: Date.from_iso8601(month <> "-01")
  defp parse_month(_), do: :error

  defp month_path(first, shift) do
    month = Calendar.strftime(Date.shift(first, month: shift), "%Y-%m")
    ~p"/spend/providers?month=#{month}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/spend/providers"}>
      <.page_header>
        Enterprise spend
        <:actions>
          <.button navigate={~p"/settings/integrations#provider-costs"} variant="outline">Manage connections</.button>
        </:actions>
      </.page_header>
      <p class="max-w-2xl text-sm text-muted-foreground">
        These reports cover complete UTC days. Recent usage can arrive late. Seat fees, taxes and credits can change your invoice.
      </p>
      <div class="flex flex-wrap items-center gap-4 text-sm">
        <.link
          :if={@first != ~D[2020-01-01]}
          id="previous-month"
          patch={month_path(@first, -1)}
          class="text-accent-ink hover:underline"
        >Previous</.link>
        <strong id="billing-dates">{if Date.before?(@last, @first),
          do: "No complete days yet",
          else: "#{@first} to #{@last} UTC"}</strong>
        <.link
          :if={Date.before?(Date.end_of_month(@first), @today)}
          id="next-month"
          patch={month_path(@first, 1)}
          class="text-accent-ink hover:underline"
        >Next</.link>
      </div>
      <div class="grid items-start gap-4 lg:grid-cols-2">
        <.card :for={{provider, title} <- @providers} id={"costs-#{provider}"} title={title}>
          <p class="mb-3 text-sm text-muted-foreground">
            <%= if provider == :chatgpt do %>
              This total includes all workspace products, including Codex and ChatGPT. Geared keeps credits separate from USD.
            <% else %>
              This amount covers Claude Code usage across the organization after discounts and before credits.
            <% end %>
          </p>
          <.async_result :let={result} assign={Map.fetch!(assigns, provider)}>
            <:loading>Reading the cost report…</:loading>
            <:failed>Geared could not read the report. Try again later.</:failed>
            <%= case result do %>
              <% reports when is_list(reports) -> %>
                <div :for={{unit, %{total: total, categories: categories}} <- reports}>
                  <p class="mb-4 text-2xl font-semibold tabular-nums">
                    {display(unit, total)}
                  </p>
                  <dl :if={provider == :claude} class="divide-y divide-border text-sm">
                    <div :for={{name, amount} <- categories} class="flex justify-between gap-4 py-2">
                      <dt class="break-words">{name}</dt>
                      <dd class="tabular-nums">{usd(amount)}</dd>
                    </div>
                  </dl>
                </div>
              <% :empty -> %>
                No usage reported for this month.
              <% :unset -> %>
                <.link
                  navigate={"/settings/integrations##{provider}"}
                  class="text-accent-ink hover:underline"
                >Connect {title}</.link>
              <% :rate_limited -> %>
                {title} reached its request limit. Try again later.
              <% reason when reason in [:unauthorized, :unreadable, :invalid_key] -> %>
                Check the key and its permissions in Integrations.
              <% _ -> %>
                Geared could not read the report. Try again later.
            <% end %>
          </.async_result>
        </.card>
      </div>
      <p class="text-sm text-muted-foreground">
        <.link href={~p"/spend"} class="text-accent-ink hover:underline">Token cost</.link>
        estimates the value of tokens in tracked sessions. Geared uses that estimate for budgets, forecasts and cost per merge. It never divides workspace charges by merges.
      </p>
    </Layouts.app>
    """
  end
end
