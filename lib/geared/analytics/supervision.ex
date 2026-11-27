defmodule Geared.Analytics.Supervision do
  @moduledoc """
  Supervision load: how much agent work each person watches over. These are
  signals to talk about with the person.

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
    it is never a parallel session (`Geared.Activity.SessionFacts`).
  - Agent hours: the time that at least one session of the person was in a
    turn.
  - Human hours: the human time of the person, the union of the human
    segments of their sessions. Keyboard hours: the keyboard time that
    Claude Code measures, a detail next to the human hours.
  - Waiting: the time from the end of a turn to the human action that
    answers it, for waits of 15 minutes or less. It is the time that agents waited for this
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

  alias Geared.{Repo, Rollups}
  alias Geared.Analytics.Timing

  @long_day 10 * 3600
  @together 60

  @doc """
  One row for each person with a session in the filters, in name order.
  `human` is the result of `Geared.Analytics.Timing.human_seconds/1` for
  the window, when the caller has it already.
  """
  def load(filters, human \\ nil) do
    tz = Geared.Analytics.timezone()
    days = filters |> days(tz) |> Enum.group_by(& &1.person)
    turns = filters |> turns(human) |> Map.new(&{&1.person, &1})

    for s <- sessions(filters, tz) do
      daily = Map.get(days, s.person, [])
      t = Map.get(turns, s.person, %{human: 0.0, wait: 0.0, short: 0})
      peaks = Enum.map(daily, & &1.peak)
      agent_seconds = Enum.sum_by(daily, &Timing.float(&1.active))

      %{
        person: s.person,
        team: s.team,
        sessions: s.sessions,
        autonomous: s.autonomous,
        median_peak: median(peaks),
        max_peak: Enum.max(peaks, fn -> nil end),
        agent_hours: agent_seconds / 3600,
        human_hours: t.human / 3600,
        keyboard_hours: Timing.float(s.keyboard) / 3600,
        wait_hours: t.wait / 3600,
        short_prompts: t.short,
        approvals: s.approvals,
        after_hours: s.after_hours,
        long_days: Enum.count(daily, &long_day?(Timing.float(&1.active))),
        days: length(daily)
      }
      |> with_rates()
    end
  end

  # The sessions of each person with a row in the filters. A session is
  # after hours when it started before 8:00 or from 19:00, or on a Saturday
  # or Sunday.
  defp sessions(filters, tz) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT person, max(team) AS team, count(*) FILTER (WHERE interactive) AS sessions,
        count(*) FILTER (WHERE NOT interactive) AS autonomous,
        coalesce(sum(approvals), 0) AS approvals, coalesce(sum(keyboard), 0) AS keyboard,
        count(*) FILTER (WHERE interactive AND (extract(isodow FROM local) IN (6, 7)
          OR local::time < '08:00' OR local::time >= '19:00')) AS after_hours
      FROM (
        SELECT root, max(person) AS person, max(team) AS team, bool_or(interactive) AS interactive,
          (min(first) AT TIME ZONE 'UTC') AT TIME ZONE $9 AS local,
          sum(approvals) AS approvals, sum(m_human_seconds) AS keyboard
        FROM rows GROUP BY root HAVING sum(events) > 0
      ) s
      WHERE person IS NOT NULL
      GROUP BY person ORDER BY person
      """,
      [tz]
    )
  end

  # The human seconds, the wait seconds and the short prompts of each
  # person.
  defp turns(filters, %{people: people}), do: turns(filters, people)

  defp turns(filters, nil) do
    human =
      Rollups.all(
        "session_spans",
        filters,
        """
        , h AS (#{Timing.human_sql()} AND person IS NOT NULL)
        #{Timing.union_seconds("SELECT * FROM h", ["person"])}
        """
      )
      |> Map.new(&{&1.person, Timing.float(&1.seconds)})

    turns(filters, human)
  end

  defp turns(filters, human) do
    Rollups.all(
      "session_turns",
      filters,
      """
      SELECT person,
        coalesce(sum(extract(epoch FROM answer_at - ended_at)) FILTER (WHERE #{Timing.counted_wait()}), 0) AS wait,
        count(*) FILTER (WHERE interactive AND short AND started_at >= $1 AND started_at < $2) AS short
      FROM rows WHERE person IS NOT NULL GROUP BY person
      """
    )
    |> Enum.map(
      &(%{&1 | wait: Timing.float(&1.wait)}
        |> Map.put(:human, Map.get(human, &1.person, 0.0)))
    )
  end

  # For each person and local day: the agent seconds (the union of the
  # turns, cut at each local midnight) and the peak of parallel sessions:
  # the highest number of turns that overlap for at least one minute. A day
  # with a turn has a peak of at least 1. Turns that only touch do not
  # overlap.
  defp days(filters, tz) do
    Rollups.all(
      "session_turns",
      filters,
      """
      , t AS (
        SELECT person, (greatest(started_at, $1) AT TIME ZONE 'UTC') AT TIME ZONE $9 AS s,
          (least(ended_at, $2) AT TIME ZONE 'UTC') AT TIME ZONE $9 AS f
        FROM rows WHERE interactive AND person IS NOT NULL AND ended_at >= $1
      ), p AS (
        SELECT person, s::date AS date, s, f FROM t
        WHERE date_trunc('day', s) = date_trunc('day', CASE WHEN f > s THEN f - interval '1 microsecond' ELSE s END)
        UNION ALL
        SELECT person, day::date, greatest(s, day), least(f, day + interval '1 day')
        FROM t, generate_series(date_trunc('day', s), date_trunc('day', f - interval '1 microsecond'), interval '1 day') AS day
        WHERE date_trunc('day', s) < date_trunc('day', f - interval '1 microsecond')
      ), ev AS (
        SELECT person, date, s AS t, 1 AS d FROM p UNION ALL SELECT person, date, f, -1 FROM p
      ), run AS (
        SELECT person, date, t, sum(d) OVER w AS n, lead(t) OVER w AS next FROM ev
        WINDOW w AS (PARTITION BY person, date ORDER BY t, d ROWS UNBOUNDED PRECEDING)
      ), peaks AS (
        SELECT person, date,
          greatest(1, max(n) FILTER (WHERE next - t >= interval '#{@together} seconds')) AS peak
        FROM run GROUP BY person, date
      )
      SELECT a.person, a.date, a.seconds AS active, peaks.peak
      FROM (#{Timing.union_seconds("SELECT person, date, s, f FROM p", ["person", "date"])}) a
      JOIN peaks ON peaks.person = a.person AND peaks.date = a.date
      """,
      [tz]
    )
  end

  @doc """
  The rows of `load/1` summed for each team, in team order. The parallel
  sessions of a team are the highest of its people. A small team shows no
  numbers, and the small teams together get one row when they are large
  enough for a viewer who may see `visible` people
  (`Geared.Analytics.Privacy.breakdown/4`).
  """
  def teams(rows, visible) do
    teams =
      rows
      |> Enum.group_by(& &1.team)
      |> Enum.map(fn {team, people} -> team_row(team, people) end)
      |> Enum.sort_by(&(&1.team || "~"))

    people = Enum.group_by(rows, & &1.team, & &1.person)
    other = fn small -> team_row(nil, Enum.filter(rows, &(&1.team in small))) end
    {teams, _total_shown?} = Geared.Analytics.Privacy.breakdown(teams, people, other, visible)
    teams
  end

  defp team_row(team, people) do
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

  @doc "Whether a day with these agent seconds has more than 10 agent hours."
  def long_day?(agent_seconds), do: agent_seconds > @long_day

  defp median([]), do: nil

  defp median(values) do
    sorted = Enum.sort(values)
    Enum.at(sorted, div(length(sorted), 2))
  end
end
