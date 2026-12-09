defmodule GearedWeb.PageAnswer do
  @moduledoc """
  The answer of a page, step 2 of the page anatomy in `docs/vision.md`:
  one sentence with the headline number, its change and its base, then one
  freshness line for the whole page. The words of the window and of the
  change come from here and from `GearedWeb.Metrics.change_words/4`, so
  every page says them the same way.

  When the data stops more than two days before the end of the window
  (`stopped` of `GearedWeb.DateRange`), the answer starts with "No data
  since Nov 26." (`no_data_since/1`). A page with its own answer line
  puts `no_data_since/1` at its start.
  """

  use GearedWeb, :html

  alias GearedWeb.{Freshness, Metrics}

  @doc """
  The window of `range` in words, for an answer sentence: "in the last 30
  days" (or "in the 30 days to Nov 26" when the data stops,
  `GearedWeb.DateRange.trailing/2`), "in all the data", "from Nov 1 to
  Nov 7", "this month" or "in October".
  """
  def window_words(%{key: "all"}), do: "in all the data"

  def window_words(%{key: "this-month"} = range) do
    if DateRange.live?(range),
      do: "this month",
      else: window_words(%{range | key: "custom"})
  end

  def window_words(%{key: "last-month", from: from, today: today}),
    do: "in " <> Calendar.strftime(from, if(from.year == today.year, do: "%B", else: "%B %Y"))

  def window_words(%{key: "custom", from: d, to: d}), do: "on #{day(d)}"
  def window_words(%{key: "custom", from: from, to: to}), do: "from #{day(from)} to #{day(to)}"
  def window_words(%{key: "24h"} = range), do: "in the " <> DateRange.trailing(range, "24 hours")

  def window_words(%{days: days} = range),
    do: "in the " <> DateRange.trailing(range, "#{days} days")

  defp day(date), do: Calendar.strftime(date, "%b %-d")

  @doc """
  Why no change shows for the window of `filters`: the data of the view
  stops before its end (`Geared.Analytics.view_stopped?/1`), or the data
  does not cover `previous`, the period before.
  """
  def no_change_reason(filters, previous) do
    if Geared.Analytics.view_stopped?(filters),
      do: "The data of this view stops before the end of the window, so no change shows.",
      else: "The data does not cover #{previous}, so no change shows."
  end

  @doc """
  The previous window of the filters in words: "the 30 days before", or
  for a month preset "the month before" and "the same days of the month
  before" (`Geared.Analytics.previous_window/1`).
  """
  def previous_words(%{step: :month}), do: "the month before"
  def previous_words(%{step: :month_to_date}), do: "the same days of the month before"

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

  @doc """
  "No data since Nov 26." at the start of an answer, when the data stops
  more than two days before the end of the window. `range` gives the day
  (`stopped` of `GearedWeb.DateRange`). A page without a range gives
  `events` (`GearedWeb.Freshness.events/2`), and the end is now.
  """
  attr :range, :map, default: nil
  attr :events, :map, default: nil

  def no_data_since(assigns) do
    assigns = assign(assigns, :day, stopped(assigns.range, assigns.events))

    ~H"""
    <span :if={@day} id="no-data-since">{no_data_since_text(@day)}</span>
    """
  end

  @doc """
  The sentence of `no_data_since/1` as text, for the stopped day (`stopped`
  of `GearedWeb.DateRange`), or nil without one. "Copy as text" and the
  digest start with it.
  """
  def no_data_since_text(nil), do: nil
  def no_data_since_text(%Date{} = stopped), do: "No data since #{day(stopped)}."

  defp stopped(%DateRange{} = range, _events), do: range.stopped
  defp stopped(nil, events), do: Freshness.stopped(events, DateTime.utc_now())

  attr :range, :map, default: nil, doc: "nil on a page without a time window"

  attr :events, :map,
    default: nil,
    doc: "the result of `GearedWeb.Freshness.events/2` on a page without a range"

  attr :compared, :boolean,
    default: true,
    doc: "false when the answer has a change, but the data does not cover the previous window"

  attr :synced, :map, default: nil, doc: "the result of `GearedWeb.Freshness.pull_requests/1`"
  slot :inner_block, required: true, doc: "the answer sentence"

  def answer(assigns) do
    assigns =
      assign(assigns,
        events: assigns.events || (assigns.range && GearedWeb.DateRange.events(assigns.range))
      )

    ~H"""
    <section id="answer" class="space-y-2">
      <p id="answer-text" class="max-w-4xl text-lg font-medium leading-snug text-balance">
        <.no_data_since range={@range} events={@events} />
        {render_slot(@inner_block)}
      </p>
      <div
        id="freshness"
        class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground"
      >
        <span :if={@range}>
          {DateRange.label(@range)}{if !@compared,
            do: ". " <> no_change_reason(DateRange.filters(@range, %{}), "the period before")}
        </span>
        <Freshness.events_line :if={@events} id="answer-data-until" data={@events} />
        <Freshness.pull_requests_line :if={@synced} id="answer-synced" data={@synced} />
      </div>
    </section>
    """
  end
end
