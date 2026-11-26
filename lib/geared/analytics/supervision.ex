defmodule Geared.Analytics.Supervision do
  @moduledoc """
  Supervision load: how much agent work each person watches over. These are
  signals to talk about with the person, not a score.

  Only interactive sessions count (`Geared.Analytics.Modes`), so a nightly
  CI run does not flag a person. Days and hours are in the dashboard time
  zone.

  All times come from `Geared.Analytics.Timing`.

  - Turns: from a human prompt to the end of the turn. A turn is cut at
    midnight.
  - Parallel sessions: for each day, the highest number of sessions in a
    turn at the same time for at least one minute (`peak/1`). The summary
    is the median and the highest of these daily peaks. The minute keeps
    out short internal threads, such as the one that the Codex terminal UI
    starts next to each session. A subagent is part of its main session, so
    it is never a parallel session (`Query.threads/1`).
  - Agent hours: the time that at least one session of the person was in a
    turn.
  - Human hours: the human time of the person, the union of the human
    intervals of their sessions. Keyboard hours: the keyboard time that
    Claude Code measures, a detail next to the human hours.
  - Waiting: the time from the end of a turn to the next human prompt, for
    waits of 15 minutes or less. It is the time that agents waited for this
    person.
  - Short prompts and approvals by hand, per agent hour. Nil without agent
    hours.
  - After hours: sessions that started before 8:00 or from 19:00, or on a
    Saturday or Sunday (`after_hours?/1`).
  - Long days: days with more than 10 agent hours (`long_day?/1`).

  Limit: the internal thread of the Codex terminal UI has its own
  conversation ID and no marker, so it counts as one more interactive
  session in the session and after-hours counts.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Analytics.Timing

  @long_day 10 * 3600
  @together 60

  @doc "One row for each person with a session in the filters, in name order."
  def load(filters) do
    keyboard = keyboard_seconds(filters)
    approvals = approvals(filters)

    filters
    |> Timing.load()
    |> Enum.filter(& &1.person)
    |> Enum.group_by(& &1.person)
    |> Enum.map(fn {person, sessions} ->
      own = Enum.filter(sessions, &(&1.mode == :interactive))
      ids = Enum.map(sessions, & &1.session_id)

      daily =
        daily(
          for s <- own, {start, finish} <- s.turns, p <- split_at_midnight(start, finish), do: p
        )

      peaks = Enum.map(daily, & &1.peak)
      agent_seconds = Enum.sum_by(daily, & &1.active)

      %{
        person: person,
        team:
          sessions |> Enum.map(& &1.team) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end),
        sessions: length(own),
        autonomous: length(sessions) - length(own),
        median_peak: median(peaks),
        max_peak: Enum.max(peaks, fn -> nil end),
        agent_hours: agent_seconds / 3600,
        human_hours: own |> Enum.flat_map(& &1.human) |> Timing.seconds() |> Kernel./(3600),
        keyboard_hours: Enum.sum_by(ids, &(keyboard[&1] || 0)) / 3600,
        wait_hours: own |> Enum.flat_map(& &1.waits) |> Enum.sum() |> Kernel./(3600),
        short_prompts: Enum.sum_by(sessions, & &1.short_prompts),
        approvals: Enum.sum_by(ids, &(approvals[&1] || 0)),
        after_hours: Enum.count(own, &after_hours?(&1.first)),
        long_days: Enum.count(daily, &long_day?(&1.active)),
        days: length(daily)
      }
      |> with_rates()
    end)
    |> Enum.sort_by(& &1.person)
  end

  @doc """
  The rows of `load/1` summed for each team, in team order. The parallel
  sessions of a team are the highest of its people.
  """
  def teams(rows) do
    rows
    |> Enum.group_by(& &1.team)
    |> Enum.map(fn {team, people} ->
      sum = fn key -> Enum.sum_by(people, &Map.fetch!(&1, key)) end

      %{
        team: team,
        people: length(people),
        median_peak: people |> Enum.map(& &1.median_peak) |> Enum.reject(&is_nil/1) |> median(),
        max_peak:
          people |> Enum.map(& &1.max_peak) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end)
      }
      |> Map.merge(
        Map.new(
          ~w(sessions autonomous agent_hours human_hours keyboard_hours wait_hours short_prompts approvals after_hours long_days days)a,
          &{&1, sum.(&1)}
        )
      )
      |> with_rates()
    end)
    |> Enum.sort_by(&(&1.team || "~"))
  end

  @doc """
  `load/1` for each of the last `weeks` weeks of 7 local days, oldest
  first, as `{last_day, row}`. The last week ends at the local midnight
  after `filters.until`, so no day is cut in two. The row is nil for a week
  without sessions.
  """
  def trend(filters, weeks \\ 8) do
    Repo.query!(
      """
      SELECT d::date - 1, d AT TIME ZONE $2
      FROM generate_series(
        date_trunc('day', $1::timestamptz AT TIME ZONE $2) + interval '1 day' - $3 * interval '7 days',
        date_trunc('day', $1::timestamptz AT TIME ZONE $2) + interval '1 day',
        interval '7 days'
      ) AS d
      """,
      [filters.until, Geared.Analytics.timezone(), weeks]
    ).rows
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [[_, since], [last_day, until]] ->
      week = %{filters | since: since, until: until}
      {last_day, week |> load() |> List.first()}
    end)
  end

  defp with_rates(row) do
    Map.merge(row, %{
      short_per_hour: rate(row.short_prompts, row.agent_hours),
      approvals_per_hour: rate(row.approvals, row.agent_hours)
    })
  end

  defp rate(_count, hours) when hours == 0, do: nil
  defp rate(count, hours), do: count / hours

  # For each local day: the peak of parallel sessions and the active seconds
  # (the union of the pieces).
  defp daily(pieces) do
    pieces
    |> Enum.group_by(fn {date, _, _} -> date end, fn {_, s, f} -> {s, f} end)
    |> Enum.map(fn {date, intervals} ->
      %{date: date, peak: peak(intervals), active: Timing.seconds(intervals)}
    end)
  end

  # The keyboard time that Claude Code measures, for each session.
  defp keyboard_seconds(filters) do
    from(p in MetricPoint,
      where: p.measure == "human_seconds" and p.temporality == delta(),
      group_by: p.session_id,
      select: {p.session_id, sum(p.value)}
    )
    |> scope(filters)
    |> Repo.all()
    |> Map.new()
  end

  # Approvals by hand of each session, as in `Geared.Analytics.Attention`.
  defp approvals(filters) do
    from(e in Event,
      where:
        e.kind == "tool_decision" and not is_nil(e.session_id) and
          fragment("?->>'decided_by' = 'user'", e.data) and
          fragment("?->>'decision' = 'accept'", e.data),
      group_by: e.session_id,
      select: {e.session_id, count(e.id)}
    )
    |> scope(filters)
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Cuts a span at each local midnight. Returns `{date, start, finish}`
  pieces, one for each day that the span touches.
  """
  def split_at_midnight(%NaiveDateTime{} = start, %NaiveDateTime{} = finish) do
    date = NaiveDateTime.to_date(start)
    midnight = NaiveDateTime.new!(Date.add(date, 1), ~T[00:00:00])

    if NaiveDateTime.compare(finish, midnight) == :gt do
      [{date, start, midnight} | split_at_midnight(midnight, finish)]
    else
      [{date, start, finish}]
    end
  end

  @doc """
  The highest number of intervals that overlap for at least one minute. A
  day with activity has a peak of at least 1. Intervals that only touch (one
  ends when the next starts) do not overlap.
  """
  def peak([]), do: 0

  def peak(intervals) do
    intervals
    |> Enum.flat_map(fn {s, f} -> [{s, 1}, {f, -1}] end)
    # At the same time, an end comes before a start.
    |> Enum.sort(fn {t1, d1}, {t2, d2} ->
      case NaiveDateTime.compare(t1, t2) do
        :eq -> d1 <= d2
        order -> order == :lt
      end
    end)
    # Before each change, `n` intervals were open since `since`.
    |> Enum.reduce({0, nil, 1}, fn {t, delta}, {n, since, best} ->
      held = since != nil and NaiveDateTime.diff(t, since) >= @together
      {n + delta, t, if(held, do: max(best, n), else: best)}
    end)
    |> elem(2)
  end

  @doc """
  Whether a local time is outside working hours: before 8:00, from 19:00,
  or on a Saturday or Sunday.
  """
  def after_hours?(%NaiveDateTime{} = local) do
    time = NaiveDateTime.to_time(local)

    Date.day_of_week(local) in [6, 7] or Time.compare(time, ~T[08:00:00]) == :lt or
      Time.compare(time, ~T[19:00:00]) != :lt
  end

  @doc "Whether a day with these agent seconds has more than 10 agent hours."
  def long_day?(agent_seconds), do: agent_seconds > @long_day

  defp median([]), do: nil

  defp median(values) do
    sorted = Enum.sort(values)
    Enum.at(sorted, div(length(sorted), 2))
  end
end
