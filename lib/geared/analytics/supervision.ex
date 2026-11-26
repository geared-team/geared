defmodule Geared.Analytics.Supervision do
  @moduledoc """
  Supervision load: how much agent work each person watches over. These are
  signals to talk about with the person, not a score.

  Only interactive sessions count (`Geared.Analytics.Modes`), so a nightly
  CI run does not flag a person. Days and hours are in the dashboard time
  zone.

  - Active spans: the events of a session, split where two events are more
    than 15 minutes apart. A session that a person resumes the next day has
    two spans, not one long one. A span is cut at midnight.
  - Parallel sessions: for each day, the highest number of sessions with an
    active span at the same time for at least one minute (`peak/1`). The
    summary is the median and the highest of these daily peaks. The minute
    keeps out short internal threads, such as the one that the Codex
    terminal UI starts next to each session. A subagent is part of its main
    session, so it is never a parallel session (`Query.threads/1`).
  - Agent hours: the time that at least one session of the person was in an
    active span.
  - Human hours: the measured human active time (Claude Code), else the
    estimate from the wait after each turn (`Geared.Analytics.Attention`).
  - Waiting: the time from the end of a turn to the next prompt, capped at
    15 minutes each. It is the time that agents waited for this person.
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
  alias Geared.Analytics.{Attention, Modes}

  @gap_minutes 15
  @long_day 10 * 3600
  @together 60

  @doc "One row for each person with a session in the filters, in name order."
  def load(filters) do
    owners = owners(filters)
    modes = Modes.of(Map.keys(owners))
    interactive = for {id, :interactive} <- modes, do: id

    days =
      interactive
      |> spans(filters)
      |> Enum.flat_map(fn {id, start, finish} ->
        for piece <- split_at_midnight(start, finish), do: {owners[id].person, id, piece}
      end)
      |> Enum.group_by(&elem(&1, 0), fn {_, id, piece} -> {id, piece} end)

    starts = session_starts(days)
    measured = measured_human(filters)
    waits = Attention.estimated_human_seconds(filters)
    counts = prompt_counts(filters)

    owners
    |> Enum.group_by(fn {_, o} -> o.person end, fn {id, o} -> {id, o.team} end)
    |> Enum.map(fn {person, sessions} ->
      ids = Enum.map(sessions, &elem(&1, 0))
      pieces = Map.get(days, person, [])
      daily = daily(pieces)
      peaks = Enum.map(daily, & &1.peak)
      agent_seconds = Enum.sum_by(daily, & &1.active)
      human = Enum.sum_by(ids, &(measured[&1] || waits[&1] || 0))
      own_starts = for id <- ids, start = starts[id], do: start

      %{
        person: person,
        team:
          sessions |> Enum.map(&elem(&1, 1)) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end),
        sessions: length(own_starts),
        autonomous: Enum.count(ids, &(modes[&1] == :autonomous)),
        median_peak: median(peaks),
        max_peak: Enum.max(peaks, fn -> nil end),
        agent_hours: agent_seconds / 3600,
        human_hours: human / 3600,
        estimated_hours: Enum.sum_by(ids, &if(measured[&1], do: 0, else: waits[&1] || 0)) / 3600,
        wait_hours: Enum.sum_by(ids, &(waits[&1] || 0)) / 3600,
        short_prompts: Enum.sum_by(ids, &elem(counts[&1] || {0, 0}, 0)),
        approvals: Enum.sum_by(ids, &elem(counts[&1] || {0, 0}, 1)),
        after_hours: Enum.count(own_starts, &after_hours?/1),
        long_days: Enum.count(daily, &long_day?(&1.active)),
        days: length(daily)
      }
      |> with_rates()
    end)
    |> Enum.sort_by(&{is_nil(&1.person), &1.person})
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
          ~w(sessions autonomous agent_hours human_hours estimated_hours wait_hours short_prompts approvals after_hours long_days days)a,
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

  # The person and team of each session with a person in the filters. Hook
  # rows of Cursor carry the person too. A subagent thread is part of its
  # main session (`Query.threads/1`), so it is never a parallel session.
  defp owners(filters) do
    from(e in Event,
      where: not is_nil(e.session_id) and not is_nil(person_sql(e.attributes)),
      left_join: t in subquery(threads(filters)),
      on: t.thread == e.session_id,
      group_by: root_sql(e.session_id, t),
      select:
        {root_sql(e.session_id, t),
         %{person: max(person_sql(e.attributes)), team: max(team_sql(e.attributes))}}
    )
    |> scope(filters)
    |> Repo.all()
    |> Map.new()
  end

  # The active spans of each session in the window, in local time, as
  # `{session_id, start, finish}`.
  defp spans([], _filters), do: []

  defp spans(ids, filters) do
    Repo.query!(
      """
      SELECT session_id, min(local), max(local) FROM (
        SELECT session_id, local, sum(gap) OVER (PARTITION BY session_id ORDER BY time) AS span
        FROM (
          SELECT session_id, time, (time AT TIME ZONE 'UTC') AT TIME ZONE $4 AS local,
            CASE WHEN time - lag(time) OVER (PARTITION BY session_id ORDER BY time)
              > make_interval(mins => $5) THEN 1 ELSE 0 END AS gap
          FROM events
          WHERE session_id = ANY($1) AND time >= $2 AND time < $3 AND kind IS NOT NULL
        ) g
      ) s
      GROUP BY session_id, span
      """,
      [ids, filters.since, filters.until, Geared.Analytics.timezone(), @gap_minutes]
    ).rows
    |> Enum.map(fn [id, start, finish] -> {id, start, finish} end)
  end

  # The local start of each session: the start of its first piece.
  defp session_starts(days) do
    for {_person, pieces} <- days, {id, {_date, start, _finish}} <- pieces, reduce: %{} do
      acc -> Map.update(acc, id, start, &Enum.min([&1, start], NaiveDateTime))
    end
  end

  # For each local day: the peak of parallel sessions and the active seconds
  # (the union of the pieces).
  defp daily(pieces) do
    pieces
    |> Enum.group_by(fn {_id, {date, _, _}} -> date end, fn {_id, {_, s, f}} -> {s, f} end)
    |> Enum.map(fn {date, intervals} ->
      %{
        date: date,
        peak: peak(intervals),
        active: union_seconds(intervals)
      }
    end)
  end

  defp measured_human(filters) do
    from(p in MetricPoint,
      where: p.measure == "human_seconds" and p.temporality == delta(),
      group_by: p.session_id,
      select: {p.session_id, sum(p.value)}
    )
    |> scope(filters)
    |> Repo.all()
    |> Map.new()
  end

  # Short prompts and approvals by hand of each session, as in
  # `Geared.Analytics.Attention`.
  defp prompt_counts(filters) do
    from(e in Event,
      where: e.kind in ["prompt", "tool_decision"] and not is_nil(e.session_id),
      group_by: e.session_id,
      select:
        {e.session_id,
         {filter(
            count(e.id),
            e.kind == "prompt" and
              fragment("(?->>'prompt_length')::int < ?", e.data, ^Attention.short_threshold())
          ),
          filter(
            count(e.id),
            e.kind == "tool_decision" and fragment("?->>'decided_by' = 'user'", e.data) and
              fragment("?->>'decision' = 'accept'", e.data)
          )}}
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

  @doc "The seconds that at least one interval covers."
  def union_seconds(intervals) do
    intervals
    |> Enum.sort_by(&elem(&1, 0), NaiveDateTime)
    |> Enum.reduce({0, nil}, fn
      {s, f}, {total, nil} ->
        {total, {s, f}}

      {s, f}, {total, {cs, cf}} ->
        if NaiveDateTime.compare(s, cf) == :gt,
          do: {total + NaiveDateTime.diff(cf, cs), {s, f}},
          else: {total, {cs, Enum.max([cf, f], NaiveDateTime)}}
    end)
    |> then(fn
      {total, nil} -> total
      {total, {cs, cf}} -> total + NaiveDateTime.diff(cf, cs)
    end)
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
