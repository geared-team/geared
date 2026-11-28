defmodule GearedWeb.ReviewLive do
  @moduledoc """
  The review of a team (`GearedWeb.Review`): signals, focus and metrics,
  for the window of the page or for 3 calendar months side by side
  (`view=month`). The page opens on 7 days, because a review is weekly.
  "Copy as text" copies the review as Markdown.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "7d"}

  alias Geared.Activity
  alias GearedWeb.{Metrics, Review, Table}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = assign(socket, view: if(params["view"] == "month", do: :month, else: :period))
    authorize(socket, params, :team, &load/1)
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{range: range, access: access, view: view} = socket.assigns
    filters = DateRange.filters(range, access)

    review =
      case view do
        :month -> Review.months(filters, range.to)
        :period -> Review.period(filters, DateRange.query(range), DateRange.label(range))
      end

    title = title(view, range, access)
    assign(socket, review: review, title: title, markdown: Review.markdown(review, title))
  end

  defp title(view, range, access) do
    teams = if access.chosen_teams, do: Enum.join(access.chosen_teams, ", "), else: "all teams"

    case view do
      :month -> "Monthly review: #{teams}"
      :period when range.key == "7d" -> "Weekly review: #{teams}"
      :period -> "Review: #{teams}"
    end
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Review">
        {@title}
        <:subtitle>{@review.window}</:subtitle>
        <:actions>
          <.pill_group>
            <.pill
              id="view-period"
              active={@view == :period}
              patch={Table.with_query(@range, view: nil)}
            >
              Period
            </.pill>
            <.pill
              id="view-month"
              active={@view == :month}
              patch={Table.with_query(@range, view: "month")}
            >
              3 months
            </.pill>
          </.pill_group>
          <Table.copy id="review-copy" text="review-markdown" />
        </:actions>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <pre id="review-markdown" class="hidden">{@markdown}</pre>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="review-signals" title="Signals">
          <ul :if={@review.signals != []} class="divide-y divide-border">
            <li
              :for={s <- @review.signals}
              id={"signal-#{s.id}"}
              class="flex items-start gap-3 py-2.5 text-sm"
            >
              <.icon
                name={signal_icon(s.tone)}
                class={["mt-0.5 size-4 shrink-0", signal_color(s.tone)]}
              />
              <span class="min-w-0 flex-1">{s.text}</span>
              <.link
                navigate={s.href}
                class="shrink-0 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground hover:text-accent-ink"
              >
                See data
              </.link>
            </li>
          </ul>
          <.empty :if={@review.signals == []}>No signal passed its gate in this window.</.empty>
          <p class="mt-3 text-xs text-muted-foreground">
            A signal is a verdict, so it waits for evidence: a change that is not within noise, a tool that fails much more often than before, an agent that stops sending, a day of spend far above normal, or a forecast over the budget. The alerts to Slack use the same rules. The metrics below always show.
          </p>
        </.card>

        <.card id="review-focus" title="Focus: what to change">
          <ul :if={@review.findings != []} class="divide-y divide-border">
            <li
              :for={f <- @review.findings}
              id={"focus-#{f.id}"}
              class="flex items-start gap-3 py-2.5"
            >
              <.icon name="hero-wrench-screwdriver" class="mt-0.5 size-4 shrink-0 text-accent-ink" />
              <div class="min-w-0 flex-1">
                <p class="text-sm font-medium">{f.title}</p>
                <p class="text-sm text-muted-foreground">{f.detail}</p>
              </div>
              <.link
                navigate={f.link}
                class="shrink-0 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground hover:text-accent-ink"
              >
                See data
              </.link>
            </li>
          </ul>
          <.empty :if={@review.findings == []}>Nothing to trim in this window.</.empty>
        </.card>
      </div>

      <.card id="review-metrics" title="Metrics">
        <div class="overflow-x-auto">
          <table id="review-table" class="w-full text-sm">
            <thead>
              <tr>
                <.th>Metric</.th>
                <.th :for={c <- @review.columns} numeric>{c.label}</.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={m <- Review.metrics()}
                id={"review-row-#{m}"}
                class="border-t border-border align-top"
              >
                <td class="min-w-36 py-2.5 pr-4 sm:min-w-44">
                  <span class="block font-medium">{Metrics.name(m)}</span>
                  <span class="block text-xs text-muted-foreground">{Metrics.get(m).base}</span>
                </td>
                <td
                  :for={c <- @review.columns}
                  id={"review-#{c.id}-#{m}"}
                  class="min-w-28 py-2.5 pr-4 text-right last:pr-0 sm:min-w-36"
                >
                  <.cell cell={c.cells[m]} />
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          Leverage, the token cost per delivered change and the escape rate are the numbers of the overview. Their change in the period view is within noise when its bootstrap interval includes 0. Every change is within noise when either window has fewer than 10 events of its base. A rate changes in percentage points, other values in percent. Select a value to see the rows behind it.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  attr :cell, :map, required: true

  defp cell(assigns) do
    ~H"""
    <div class="flex flex-col items-end gap-1">
      <.link
        navigate={@cell.href}
        class="font-semibold tabular-nums underline decoration-border underline-offset-4 hover:text-accent-ink hover:decoration-accent-ink"
      >
        {@cell.value}
      </.link>
      <span :if={@cell.detail} class="text-xs tabular-nums text-muted-foreground">
        {@cell.detail}
      </span>
      <.change :if={@cell.change} change={@cell.change} />
      <.low_confidence
        :if={@cell.low_confidence}
        n={elem(@cell.low_confidence, 0)}
        unit={elem(@cell.low_confidence, 1)}
      />
    </div>
    """
  end

  defp signal_icon(:better), do: "hero-arrow-trending-up-micro"
  defp signal_icon(_tone), do: "hero-exclamation-triangle-micro"

  defp signal_color(:better), do: "text-success"
  defp signal_color(_tone), do: "text-destructive"
end
