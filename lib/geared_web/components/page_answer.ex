defmodule GearedWeb.PageAnswer do
  @moduledoc """
  The answer of a page, step 2 of the page anatomy in `docs/vision.md`:
  one sentence with the headline number, its change and its base, then one
  freshness line for the whole page. The words of the window and of the
  change come from here and from `GearedWeb.Metrics.change_words/4`, so
  every page says them the same way.
  """

  use GearedWeb, :html

  alias GearedWeb.{Freshness, Metrics}

  @doc """
  The window of `range` in words, for an answer sentence: "in the last 30
  days", "in all the data" or "from Nov 1 to Nov 7".
  """
  def window_words(%{key: "24h"}), do: "in the last 24 hours"
  def window_words(%{key: "all"}), do: "in all the data"
  def window_words(%{key: "custom", from: d, to: d}), do: "on #{day(d)}"
  def window_words(%{key: "custom", from: from, to: to}), do: "from #{day(from)} to #{day(to)}"
  def window_words(%{days: days}), do: "in the last #{days} days"

  defp day(date), do: Calendar.strftime(date, "%b %-d")

  @doc "The previous window of the filters in words: \"the 30 days before\"."
  def previous_words(%{since: since, until: until}) do
    case round(DateTime.diff(until, since) / 86_400) do
      days when days <= 1 -> "the day before"
      days -> "the #{days} days before"
    end
  end

  @doc """
  The headline value of the previous window of the filters, from `fun`,
  or nil when the data does not cover that window
  (`Geared.Analytics.previous_window/1`).
  """
  def previous(filters, fun) do
    case Geared.Analytics.previous_window(filters) do
      nil -> nil
      window -> fun.(window)
    end
  end

  @doc """
  The change sentence part of `metric`: ", 12% more than the 30 days
  before", or "" without a change.
  """
  def change_part(metric, now, before, filters) do
    case before && Metrics.change_words(metric, now, before, previous_words(filters)) do
      nil -> ""
      words -> ", " <> words
    end
  end

  attr :range, :map, default: nil, doc: "nil on a page without a time window"

  attr :events, :map,
    default: nil,
    doc: "the result of `GearedWeb.Freshness.events/1` on a page without a range"

  attr :compared, :boolean,
    default: true,
    doc: "false when the answer has a change, but the data does not cover the previous window"

  attr :synced, :map, default: nil, doc: "the result of `GearedWeb.Freshness.pull_requests/1`"
  slot :inner_block, required: true, doc: "the answer sentence"

  def answer(assigns) do
    assigns =
      assign(assigns, events: assigns.events || (assigns.range && assigns.range.data_until))

    ~H"""
    <section id="answer" class="space-y-2">
      <p id="answer-text" class="max-w-4xl text-lg font-medium leading-snug text-balance">
        {render_slot(@inner_block)}
      </p>
      <div
        id="freshness"
        class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground"
      >
        <span :if={@range}>
          {DateRange.label(@range)}{if !@compared,
            do: ". The data does not cover the period before, so no change shows."}
        </span>
        <Freshness.events_line :if={@events} id="answer-data-until" data={@events} />
        <Freshness.pull_requests_line :if={@synced} id="answer-synced" data={@synced} />
      </div>
    </section>
    """
  end
end
