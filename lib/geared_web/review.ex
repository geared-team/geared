defmodule GearedWeb.Review do
  @moduledoc """
  The review of the teams of the filters, for the home page
  (`GearedWeb.HomeLive`):

  - Signals: the verdicts that passed their gates: a change of the
    changes per human hour, the cost per change or the reverted or failed
    share that is better or worse
    (`period/5`), and a tool failure jump, a silent source, a spike day and
    a forecast over the budget (`alert_signals/4`). The alert signals use
    the rules of the alerts (`Geared.Notify`, `Geared.Analytics.Alerts`),
    so the page and the alerts agree.
  - Metrics: the metrics of the registry (`GearedWeb.Metrics`), each with
    its value, its base counts, its change and its low confidence label.
    Each value links to the rows behind it.

  The period view reviews the window of the page against the window of
  the same length before it. Leverage, the cost per change and the escape
  rate come from `GearedWeb.Answers`, with the interval of the change, as
  in the three answers of the home page. The other changes use only the
  count gate.

  The month view shows the calendar month of the end of the window and the
  2 months before, side by side, in the dashboard time zone. Each month
  compares with the month before, with the count gate only. A month that
  is not complete has no change of its totals, because a part of a month
  is always smaller than a whole month. Its rates and ratios have a change.
  """

  alias Geared.{Analytics, Repo}
  alias Geared.Analytics.{Alerts, Burn, Permissions}
  alias GearedWeb.{Answers, Filters, Format, Metrics}

  # The three totals of the home page and the escaped count lead, then the
  # ratios under them.
  @metrics ~w(deliveries escaped spend human_hours leverage cost_per_change escape_rate interactive_deliveries pull_requests sessions approvals_by_hand tool_failure_rate agent_time)a

  # The metrics that add up over a window. A part of a month has no change
  # of these.
  @totals ~w(interactive_deliveries deliveries human_hours spend pull_requests sessions approvals_by_hand agent_time)a

  # The metrics of the three answers of the home page.
  @answers %{leverage: :ratio, cost_per_change: :friction, escape_rate: :slip}

  # The escaped count is the escape rate as a count, so its change and low
  # confidence label are those of the escape rate. A count of escapes rises
  # with the deliveries, so its own change would read worse when only the
  # deliveries grew.
  @judged_by %{escaped: :escape_rate}

  # The list behind each metric: the page and the clicked dimension.
  @targets %{
    leverage: {"/delivery#pull-requests", slip: "merged"},
    interactive_deliveries: {"/delivery#pull-requests", slip: "merged"},
    deliveries: {"/delivery#pull-requests", slip: "merged"},
    human_hours: {"/attention", []},
    cost_per_change: {"/sessions", []},
    spend: {"/sessions", []},
    escape_rate: {"/delivery#pull-requests", escaped: "1"},
    escaped: {"/delivery#pull-requests", escaped: "1"},
    pull_requests: {"/delivery#pull-requests", []},
    sessions: {"/sessions", []},
    approvals_by_hand: {"/permissions", []},
    tool_failure_rate: {"/spend", []},
    agent_time: {"/sessions", []}
  }

  def metrics, do: @metrics

  @doc """
  The numbers of the window of `filters` and of the window of the same
  length before it, for `period/5`. They do not depend on
  `Geared.Analytics.period/1`, so a page can load both at the same time.
  """
  def extras(filters) do
    previous = Analytics.previous_window(filters)

    Analytics.concurrently(%{
      now: fn -> extra(filters) end,
      before: fn -> previous && extra(previous) end
    })
  end

  @doc """
  The review of the window of `filters` against the window of the same
  length before it, from `period` (`Geared.Analytics.period/1`) and
  `extras` (`extras/1`). `range_query` is the window in the URL of the
  links (`GearedWeb.DateRange.query/1`), and `label` names the window.
  It has no signals of the alert rules (`alert_signals/3`).
  """
  def period(filters, range_query, label, period, extras) do
    total = period.overview.total
    answers = Answers.answers(total, period.previous, period.context)
    row = row(total, extras.now)
    before = period.previous && extras.before && row(period.previous, extras.before)

    # An answer that Geared cannot know, such as Leverage without a GitHub
    # token, shows "–" as on the home page.
    cells =
      Map.new(@metrics, fn m ->
        cell =
          cell(m, row, range_query, filters, fn
            m when is_map_key(@answers, m) ->
              a = answers[@answers[m]]
              {a.change, a.low_confidence}

            m ->
              {change(m, row, before), Metrics.low_confidence(m, row)}
          end)

        a = @answers[m] && answers[@answers[m]]
        {m, if(a && a.value == "–", do: %{cell | raw: nil, value: "–"}, else: cell)}
      end)

    days = round(DateTime.diff(filters.until, filters.since) / 86_400)

    %{
      view: :period,
      answers: answers,
      window:
        if(before,
          do: "#{label}, compared with the #{days(days)} before.",
          else: "#{label}. The data does not cover the #{days(days)} before, so no change shows."
        ),
      columns: [%{id: "period", label: label, partial: false, cells: cells}],
      signals: metric_signals(cells)
    }
  end

  @doc """
  The review of the calendar month of `to` (a local date) and the 2 months
  before, side by side, at `now`. The month before them gives the change
  of the first month.
  """
  def months(filters, to, now \\ DateTime.utc_now()) do
    months = month_windows(to, now)

    numbers =
      months
      |> Map.new(fn m ->
        w = Map.merge(filters, %{since: m.since, until: m.until})
        {m.key, fn -> %{total: Analytics.overview(w).total, extra: extra(w)} end}
      end)
      |> Analytics.concurrently()

    rows = Map.new(numbers, fn {key, n} -> {key, row(n.total, n.extra)} end)

    # Leverage without a GitHub token is "–", as on the home page.
    no_token? = Geared.Outcomes.status() == :no_token

    columns =
      for [before, m] <- Enum.chunk_every(months, 2, 1, :discard) do
        row = rows[m.key]
        before = rows[before.key]
        range_query = %{from: Date.to_iso8601(m.first), to: Date.to_iso8601(m.last)}
        w = Map.merge(filters, %{since: m.since, until: m.until})

        cells =
          Map.new(@metrics, fn metric ->
            cell =
              cell(metric, row, range_query, w, fn metric ->
                change =
                  if m.partial and metric in @totals, do: nil, else: change(metric, row, before)

                {change, Metrics.low_confidence(metric, row)}
              end)

            {metric,
             if(metric == :leverage and no_token?, do: %{cell | raw: nil, value: "–"}, else: cell)}
          end)

        %{
          id: m.key,
          label: Calendar.strftime(m.first, "%B %Y") <> if(m.partial, do: " (to date)", else: ""),
          partial: m.partial,
          cells: cells
        }
      end

    %{
      view: :month,
      window:
        "#{Enum.map_join(columns, ", ", & &1.label)}. Each month compares with the month before. A month to date has no change of its totals.",
      columns: columns
    }
  end

  # The calendar months of `to` and the 3 months before, in the dashboard
  # time zone. Postgres converts the times. The current month ends at now.
  defp month_windows(to, now) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT to_char(m, 'YYYY-MM'), m::date, (m + interval '1 month' - interval '1 day')::date,
          m AT TIME ZONE $2, (m + interval '1 month') AT TIME ZONE $2,
          least((m + interval '1 month' - interval '1 day')::date, ($3::timestamptz AT TIME ZONE $2)::date)
        FROM generate_series(date_trunc('month', $1::date::timestamp) - interval '3 months',
          date_trunc('month', $1::date::timestamp), interval '1 month') m
        """,
        [to, Analytics.timezone(), now]
      )

    for [key, first, last, since, stop, so_far] <- rows do
      partial = DateTime.compare(stop, now) == :gt

      %{
        key: key,
        first: first,
        last: if(partial, do: so_far, else: last),
        since: since,
        until: if(partial, do: now, else: stop),
        partial: partial
      }
    end
  end

  # The headline numbers, the approvals by hand and the tool calls of a
  # window, from the functions of the other pages.
  defp extra(filters) do
    Analytics.concurrently(%{
      headline: fn -> Analytics.headline(filters) end,
      approvals: fn -> Permissions.approvals_by_hand(filters) end,
      tools: fn -> Analytics.tool_results(filters) end
    })
  end

  # The overview total with the counts of the other metrics, so the count
  # gate of `GearedWeb.Metrics.few?/2` can read them.
  defp row(total, extra) do
    calls = Enum.sum_by(extra.tools, & &1.calls)

    Map.merge(total, %{
      sessions: extra.headline.sessions,
      pull_requests: extra.headline.pull_requests,
      commits: extra.headline.commits,
      approvals: extra.approvals,
      tool_calls: calls,
      tool_failures: Enum.sum_by(extra.tools, & &1.failures),
      agent_seconds: extra.headline.agent_seconds
    })
  end

  @doc "The value of `metric` in a row of `row/2`, nil when Geared cannot know it."
  def value(:leverage, r), do: r.ratio
  def value(:interactive_deliveries, r), do: r.deliveries - r.autonomous_deliveries
  def value(:deliveries, r), do: r.deliveries
  def value(:human_hours, r), do: r.human_hours
  def value(:cost_per_change, r), do: r.spend_per_delivery
  def value(:spend, r), do: r.spend
  def value(:escape_rate, r), do: r[:escape]
  def value(:escaped, %{deliveries: 0}), do: nil
  def value(:escaped, r), do: r.escaped
  def value(:pull_requests, r), do: r.pull_requests
  def value(:sessions, r), do: r.sessions
  def value(:approvals_by_hand, r), do: r.approvals
  def value(:tool_failure_rate, %{tool_calls: 0}), do: nil
  def value(:tool_failure_rate, r), do: r.tool_failures / r.tool_calls
  def value(:agent_time, r), do: r.agent_seconds

  @doc """
  The escaped cell of `period/5` as a line under Delivered: "2 of 40
  changes reverted or failed". Nil without a delivered change.
  """
  def escaped_line(%{raw: nil}), do: nil
  def escaped_line(cell), do: "#{cell.value} #{cell.detail} reverted or failed"

  # The base counts next to a value: the data always shows.
  defp detail(:leverage, r),
    do:
      "#{count(r.deliveries - r.autonomous_deliveries, "change", "changes")} in #{Metrics.hours(r.human_hours)}"

  defp detail(:cost_per_change, r),
    do: "#{Format.usd(r.spend)} for #{count(r.deliveries, "change", "changes")}"

  defp detail(metric, %{deliveries: 0}) when metric in [:escape_rate, :escaped],
    do: "no change"

  defp detail(:escape_rate, r),
    do: "#{r.escaped} of #{count(r.deliveries, "change", "changes")}"

  defp detail(:escaped, r), do: "of #{count(r.deliveries, "change", "changes")}"

  defp detail(:tool_failure_rate, r),
    do: "#{GearedWeb.Table.count(r.tool_failures)} of #{count(r.tool_calls, "call", "calls")}"

  defp detail(_metric, _row), do: nil

  defp count(1, one, _many), do: "1 #{one}"
  defp count(n, _one, many), do: "#{GearedWeb.Table.count(n)} #{many}"

  defp days(1), do: "day"
  defp days(n), do: "#{n} days"

  defp change(_metric, _row, nil), do: nil

  defp change(metric, row, before) do
    Metrics.change(metric, value(metric, row), value(metric, before),
      noise: Metrics.few?(metric, row) or Metrics.few?(metric, before)
    )
  end

  defp cell(metric, row, range_query, filters, judge) do
    {change, low} = judge.(Map.get(@judged_by, metric, metric))
    {target, dims} = @targets[metric]

    raw = value(metric, row)

    %{
      raw: raw,
      value: Metrics.format(metric, raw),
      detail: detail(metric, row),
      change: change,
      low_confidence: low,
      href: Filters.path(range_query, filters, target, dims)
    }
  end

  @doc """
  The signals of the alert rules for the window of `filters`: a tool
  failure jump, a silent source, a spike day and a forecast over the
  budget. `asked` is the end of the window that the reader asked for
  (`GearedWeb.DateRange.asked_until/2`). The tool failure rule looks back
  from the end of the window, which ends at the newest event. The silent
  source rule looks back from `asked`, because a source that stopped is
  what it looks for. The forecast shows when `asked` is now. The silent
  source rule reads the raw events, so a page loads these signals once and
  not again after each ingest. With `teams?`, the rules check each team and
  a signal of a team names the team. Without it, the rules check the whole
  org, as the alerts do.
  """
  def alert_signals(filters, range_query, teams?, asked \\ DateTime.utc_now()) do
    live? = abs(DateTime.diff(DateTime.utc_now(), asked)) < 60
    by = if teams?, do: :team, else: :org

    found =
      Analytics.concurrently(%{
        tools: fn -> Alerts.tool_failures(filters, filters.until, by) end,
        sources: fn -> Alerts.sources(filters, asked, by) end,
        spikes: fn -> Burn.spike_days(filters) end,
        burn: fn -> if live?, do: Burn.burn(filters, asked) end
      })

    who = if teams?, do: &who/1, else: fn _team -> "" end

    tool_signals(found.tools, range_query, filters, who) ++
      source_signals(found.sources, range_query, filters, who) ++
      spike_signals(found.spikes, filters) ++
      budget_signals(found.burn, range_query, filters)
  end

  # Only the three answers of the home page give a signal: in the period
  # view their change also passes the bootstrap interval. The other
  # changes show in the table with the count gate only, which is too weak
  # for a signal.
  defp metric_signals(cells) do
    for m <- @metrics,
        is_map_key(@answers, m),
        cell = cells[m],
        cell.change && cell.change.verdict in [:better, :worse] do
      %{
        id: "metric-#{m}",
        tone: cell.change.verdict,
        text: "#{Metrics.name(m)} got #{Metrics.verdict_word(cell.change.verdict)}.",
        numbers: "#{cell.value}, #{cell.change.text}",
        href: cell.href
      }
    end
  end

  defp tool_signals(rows, range_query, filters, who) do
    c = Alerts.tool_config()

    for r <- rows, r.jump do
      %{
        id: "tool-#{r.team || "none"}-#{r.tool}",
        tone: :worse,
        text: "#{who.(r.team)}#{r.tool} fails more often.",
        numbers:
          "#{pct(r.rate)} of #{r.calls} calls in the last #{c[:window_hours]} h, #{pct(r.before_rate)} of #{r.before_calls} in the #{c[:baseline_days]} days before",
        href:
          Filters.path(range_query, filters, "/sessions",
            tool_error: r.tool,
            team: r.team || team(filters)
          )
      }
    end
  end

  defp source_signals(rows, range_query, filters, who) do
    c = Alerts.silence_config()

    for r <- rows, r.silent do
      source = if r.source == "hook", do: "hook", else: "OpenTelemetry"

      %{
        id: "silent-#{r.team || "none"}-#{r.agent}-#{r.source}",
        tone: :worse,
        text: "#{who.(r.team)}#{Format.agent_label(r.agent)} stopped sending #{source} events.",
        numbers:
          "last event #{Calendar.strftime(r.last, "%Y-%m-%d %H:%M")} UTC, #{r.events} events in the #{c[:baseline_days]} days before, gate #{c[:silent_hours]} h",
        href: Filters.path(range_query, filters, "/data-health", team: r.team || team(filters))
      }
    end
  end

  defp spike_signals(spikes, filters) do
    min = Application.get_env(:geared, :spike_alert)[:min_usd]

    for s <- spikes, s.cost >= min do
      day = Date.to_iso8601(s.day)

      %{
        id: "spike-#{day}",
        tone: :worse,
        text: "Spend on #{day} was far above a normal day.",
        numbers:
          "#{Format.usd(s.cost)}, #{Float.round(s.cost / s.median, 1)} times the median day of #{Format.usd(s.median)}",
        href: Filters.path(%{from: day, to: day}, filters, "/sessions")
      }
    end
  end

  defp budget_signals(%{budget: budget} = burn, range_query, filters) when is_number(budget) do
    href = Filters.path(range_query, filters, "/spend")

    cond do
      burn.spent >= budget ->
        [
          %{
            id: "budget",
            tone: :worse,
            text: "Spend this month is over the budget.",
            numbers: "#{Format.usd(burn.spent)} of #{Format.usd(budget)}",
            href: href
          }
        ]

      burn.forecast && burn.forecast.end > budget ->
        [
          %{
            id: "forecast",
            tone: :worse,
            text: "The forecast for this month is over the budget.",
            numbers:
              "about #{Format.usd(burn.forecast.end)}, 80% range #{Format.usd(burn.forecast.low)} to #{Format.usd(burn.forecast.high)}, budget #{Format.usd(budget)}",
            href: href
          }
        ]

      true ->
        []
    end
  end

  defp budget_signals(_burn, _range_query, _filters), do: []

  # The team of a row, when the view has more than one team.
  defp who(nil), do: "Sessions without a team: "
  defp who(team), do: "#{team}: "

  defp team(%{chosen_teams: [_ | _] = teams}), do: Enum.join(teams, ",")
  defp team(_filters), do: nil

  defp pct(share), do: "#{round(share * 100)}%"

  @doc """
  The home page as Markdown, for "Copy as text": the title, the window,
  the overall answer, the signals, the focus and a table of the metrics
  with one column for each window. `review` has `window`, `answer`,
  `signals`, `findings` and `metrics`, the result of `period/5` or
  `months/3`. Links are absolute.
  """
  def markdown(review, title) do
    base = GearedWeb.Endpoint.url()
    link = fn href -> "#{base}#{href}" end

    signals =
      case review.signals do
        [] -> "No signal passed its gate."
        list -> Enum.map_join(list, "\n", &"- #{&1.text} #{&1.numbers}. #{link.(&1.href)}")
      end

    focus =
      case review.findings do
        [] -> "Nothing to trim in this window."
        list -> Enum.map_join(list, "\n", &"- **#{&1.title}**: #{&1.detail} #{link.(&1.link)}")
      end

    columns = review.metrics.columns
    head = ["Metric" | Enum.map(columns, & &1.label)]

    rows =
      for m <- @metrics do
        [Metrics.label(m) | Enum.map(columns, &cell_text(&1.cells[m]))]
      end

    table =
      [head, Enum.map(head, fn _ -> "---" end) | rows]
      |> Enum.map_join("\n", fn cells ->
        "| " <> Enum.map_join(cells, " | ", &String.replace(&1, "|", "\\|")) <> " |"
      end)

    Enum.join(
      [
        "# #{title}",
        review.window,
        review.answer,
        "## Signals",
        signals,
        "## Focus",
        focus,
        "## Metrics",
        review.metrics.window,
        table
      ],
      "\n\n"
    )
  end

  defp cell_text(cell) do
    [
      cell.value,
      cell.detail && "(#{cell.detail})",
      cell.change && Metrics.change_text(cell.change),
      cell.low_confidence &&
        Metrics.low_confidence_text(elem(cell.low_confidence, 0), elem(cell.low_confidence, 1))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end
end
