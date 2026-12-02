defmodule Geared.Analytics.Timing do
  @moduledoc """
  The timing of each session, and the human time of each person. Every page
  that shows human time, waits or agent hours reads it from here. The turns
  come from `session_turns` (`Geared.Rollups`), which Geared builds from
  all the rows of each session, so a change of these rules needs a rebuild
  of the rollups.

  For each session, from all its rows:

  - Turns: a turn starts at a human prompt. It ends at the first turn end
    (a hook `Stop`) after the prompt while no background task runs. When
    there is no such turn end before the next human prompt, the turn ends
    at the last event before that prompt. Agent working time is the time in
    turns.
  - Human actions: the prompt of a turn when a person started it, the
    decisions by hand and the interrupts inside it. A prompt that an agent
    started (`agent_started`) is not a human action.
  - Waits: from the end of a turn to the human action that answers it: the
    next prompt when a person started it, or the end of the session,
    whichever comes first. This is human response time, a statistic
    (`wait_end/1`, `counted_wait/0`), not a part of human time. A wait
    before a prompt that an agent started has no answer. A permission
    prompt stops the agent inside a turn, so its wait is not one of these
    waits: it is in the turn, and its measured time is in
    `Geared.Analytics.Permissions.waits/1`.
  - Human segments (`segments/2`), with a threshold of 15 minutes. One rule
    gives them: a person is present for the 15 minutes before each human
    action, and while the agent runs, for 15 minutes after it.
    - Lead-in: the 15 minutes before the first human action of a turn, the
      time to read the agent output and to write the prompt. The human
      actions after the first one are inside Agent running.
    - Agent running: from the first human action of a turn to its end, but
      only until 15 minutes after the last human action.
    - Close: the 15 minutes before a session end that answers a turn
      (`close_at/0`).
    So a wait of 15 minutes or less counts whole, and a longer wait counts
    its last 15 minutes. A lead-in can reach back into the turn before.
    Only interactive sessions (`Geared.Analytics.Modes`) have human
    segments and waits.

  A window cuts the turns and the segments at its start and its end. A
  turn that starts up to 30 minutes (the largest threshold of `band/0`)
  after the end of a window can give a lead-in inside it.

  No study validates the threshold, so `band/2` gives the human time at 5,
  15 and 30 minutes from the same turn rows.

  Human prompts:

  - A hook prompt (`UserPromptSubmit`) carries `prompt_origin`. Only
    `human` is human. A prompt without an origin is human (old clients).
  - When the hook prompts of a session carry a `prompt_id`, the client runs
    the hook for every typed prompt. So the prompts of that session are its
    hook prompts, and an OpenTelemetry prompt without a hook prompt of the
    same ID was not typed by a person, for example a subagent hand-back.
  - Else the prompts are the OpenTelemetry prompts, or the hook prompts
    when the session has no OpenTelemetry prompt (Cursor, OpenCode).

  The human time of a person is the union of the human segments of all
  their sessions, so two parallel sessions count once. The human time of a
  team is the sum over its people. A session without a person counts
  alone. Claude Code also measures keyboard time (`active_time` of type
  `user`). It is far smaller than the time a person spends with an agent,
  so it is a detail, not human time.

  A subagent thread with its own session ID is part of its main session,
  so it has no turns of its own.
  """

  alias Geared.Rollups

  @away 15 * 60
  @band [5 * 60, 15 * 60, 30 * 60]
  @short 20

  def short_threshold, do: @short
  def away, do: @away

  @doc "The thresholds of the sensitivity band, in seconds."
  def band, do: @band

  @doc """
  SQL for the human segments of the turn rows of the query `turns`, with a
  threshold of `away` seconds: each interactive turn row with `kind`
  (`lead`, `running` or `close`) and the times `s` and `f`. Empty segments are not
  there. `session_spans` merges these segments at the default threshold,
  and `Geared.Analytics.AttentionFlow` sweeps the same ones, so the two
  give the same human time.
  """
  def segments(turns, away \\ @away) do
    """
    SELECT t.*, x.kind, x.s, x.f FROM (#{turns}) t
    CROSS JOIN LATERAL (VALUES
      ('lead', first_action - interval '#{away} seconds', first_action),
      ('running', first_action, #{running_end(away)}),
      ('close', #{close_at()} - interval '#{away} seconds', #{close_at()})
    ) x(kind, s, f)
    WHERE t.interactive AND x.f > x.s
    """
  end

  @doc """
  SQL for the session end that answers the turn of a turn row, else NULL.
  When the answer is the next prompt, that prompt is the first human action
  of the next turn, which has its own lead-in.
  """
  def close_at, do: "CASE WHEN answer_at IS DISTINCT FROM next_at THEN answer_at END"

  @doc """
  SQL for the end of the Agent running segment of a turn row: the turn end,
  or `away` seconds after the last human action when that is earlier. The
  segment starts at `first_action`, and has no start when that is NULL.
  """
  def running_end(away \\ @away), do: "least(ended_at, last_action + interval '#{away} seconds')"

  @doc """
  SQL for the end of a counted wait of a turn row, a statistic of human
  response time: the answer when the wait is `away` seconds or less, else
  NULL.
  """
  def wait_end(away \\ @away),
    do: "CASE WHEN answer_at - ended_at <= interval '#{away} seconds' THEN answer_at END"

  @doc "SQL for the turn rows whose wait counts in the window `$1` to `$2`."
  def counted_wait,
    do:
      "interactive AND answer_at >= $1 AND answer_at < $2 AND answer_at - ended_at <= interval '#{@away} seconds'"

  @doc """
  SQL that sums the seconds that at least one interval covers, for each
  group of `keys`, from a query `intervals` with the columns `s` and `f`
  and the keys. Sorted by start, an interval adds only its part after the
  latest end of the intervals before it, because those intervals cover all
  the time from its start to that end. One sort and one window give the
  union.
  """
  def union_seconds(intervals, keys) do
    partition = Enum.join(keys, ", ")

    """
    SELECT #{partition},
      sum(greatest(extract(epoch FROM f - greatest(s, coalesce(prev, s))), 0)) AS seconds
    FROM (
      SELECT *, max(f) OVER (PARTITION BY #{partition} ORDER BY s, f
        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS prev
      FROM (#{intervals}) i
    ) p
    GROUP BY #{partition}
    """
  end

  @doc """
  SQL for the engaged spans in `rows` (`session_spans`), cut at the
  window: `s`, `f`, the `team`, the `person` and `who`, a hash of the
  person or of the session without one.
  """
  def human_sql do
    """
    SELECT team, #{who()} AS who, person,
      greatest(started_at, $1) AS s, least(ended_at, $2) AS f
    FROM rows WHERE true
    """
  end

  # The person of a row, or the session without one, as a 64-bit hash: a
  # sort by a number is faster than a sort by text. Two of 10^5 people or
  # sessions have the same hash with a chance of about 1 in 10^9.
  defp who, do: "hashtextextended(coalesce(person, 'session:' || session_id), 0)"

  @doc """
  The human seconds in the filters: `total` sums the people, and `teams`
  sums the people of each team. A person who works for two teams counts in
  both teams, and once in the total. `people` has the seconds of each
  person, and under nil the seconds of the sessions without a person, each
  session on its own. So `total` is the sum of the `people` values.
  """
  def human_seconds(filters) do
    filters |> human_seconds_windows([{filters.since, filters.until}]) |> Map.values() |> hd()
  end

  @doc """
  The human seconds of several windows of the same filters, from one
  query: a map from `{since, until}` to the result of `human_seconds/1` for
  that window. The ends of the windows cut the time into pieces, and the
  union of a person in a window is the sum of their unions in its pieces.
  So the query reads and sorts each span once, not once for each window.
  The union of a person in one team is also their part of the total, so
  only the people of two or more teams need a second union.
  Each window must be a whole number of pieces, which holds when the
  windows only touch or nest at their ends, as on the home page.

  The query gives the pieces in whole microseconds, the unit of a
  timestamp, so the sums over the pieces are exact. A window gives the
  same number for any cut into pieces, so two pages that cut it
  differently show the same number.
  """
  def human_seconds_windows(filters, windows) do
    bounds =
      windows
      |> Enum.flat_map(&Tuple.to_list/1)
      |> Enum.uniq_by(&DateTime.to_unix(&1, :microsecond))
      |> Enum.sort(DateTime)

    pieces = Enum.zip(bounds, tl(bounds))
    naive = &DateTime.to_naive/1

    # The pieces touch, so a span meets only the pieces from the piece of
    # its start to the piece of its end (`width_bucket`). The join does not
    # compare each span with each piece.
    rows =
      Rollups.all(
        "session_spans",
        %{filters | since: hd(bounds), until: List.last(bounds)},
        """
        , p AS (
          SELECT * FROM unnest($9::timestamp[], $10::timestamp[]) WITH ORDINALITY AS p(ps, pf, i)
        ),
        h AS (
          SELECT p.ps, x.team, x.who, x.person, greatest(x.s, p.ps) AS s, least(x.f, p.pf) AS f
          FROM (#{human_sql()}) x
          CROSS JOIN LATERAL generate_series(
            greatest(width_bucket(x.s, $9::timestamp[]), 1), width_bucket(x.f, $9::timestamp[])
          ) g(i)
          JOIN p ON p.i = g.i AND x.f > p.ps AND x.s < p.pf
        )
        , u AS (#{union_seconds("SELECT * FROM h", ["ps", "team", "who"])}),
        multi AS (SELECT ps, who FROM u GROUP BY ps, who HAVING count(*) > 1),
        names AS (SELECT DISTINCT who, person FROM h)
        SELECT ps, false AS total, team, NULL AS person, (sum(seconds) * 1000000)::bigint AS micros
        FROM u GROUP BY ps, team
        UNION ALL
        SELECT ps, true, NULL, names.person, (sum(seconds) * 1000000)::bigint FROM (
          SELECT ps, who, seconds FROM u WHERE NOT EXISTS
            (SELECT 1 FROM multi m WHERE m.ps = u.ps AND m.who = u.who)
          UNION ALL
          SELECT ps, who, seconds
          FROM (#{union_seconds("SELECT h.* FROM h JOIN multi USING (ps, who)", ["ps", "who"])}) m
        ) t JOIN names USING (who)
        GROUP BY ps, names.person
        """,
        [Enum.map(pieces, &naive.(elem(&1, 0))), Enum.map(pieces, &naive.(elem(&1, 1)))]
      )
      |> Enum.group_by(
        &(&1.ps
          |> DateTime.from_naive!("Etc/UTC")
          |> DateTime.to_unix(:microsecond))
      )

    Map.new(windows, fn {since, until} = window ->
      inside =
        for {ps, pf} <- pieces,
            DateTime.compare(ps, since) != :lt and DateTime.compare(pf, until) != :gt,
            row <- Map.get(rows, DateTime.to_unix(ps, :microsecond), []),
            do: row

      {window,
       %{
         total: inside |> Enum.filter(& &1.total) |> Enum.sum_by(& &1.micros) |> seconds(),
         teams: sum_by_key(for(%{total: false} = r <- inside, do: {r.team, r.micros})),
         people: sum_by_key(for(%{total: true} = r <- inside, do: {r.person, r.micros}))
       }}
    end)
  end

  defp sum_by_key(pairs) do
    pairs
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {k, micros} -> {k, micros |> Enum.sum() |> seconds()} end)
  end

  defp seconds(micros), do: micros / 1_000_000

  @doc """
  The human seconds in the filters for each item of `aways`, as a map. A
  threshold of `band/0` gives the sum over the people of the union of the
  segments at that threshold, from the turn rows, so 15 minutes equals the
  total of `human_seconds/1`. `:uncapped` gives the union of the whole
  turns, the lead-ins and the closes, which is Agent running without its
  cap, plus the lead-ins and the closes.
  """
  def band(filters, aways \\ @band) do
    turns =
      "SELECT session_id, person, interactive, started_at, first_action, last_action, ended_at, next_at, answer_at FROM rows"

    segments =
      Enum.map_join(aways, " UNION ALL ", fn away ->
        "SELECT '#{away}' AS away, session_id, person, s, f FROM (#{band_segments(turns, away)}) s_#{away}"
      end)

    found =
      Rollups.all(
        "session_turns",
        filters,
        """
        , h AS (
          SELECT away, #{who()} AS who, greatest(s, $1) AS s, least(f, $2) AS f
          FROM (#{segments}) x WHERE f > $1 AND s < $2
        )
        SELECT away, sum(seconds) AS seconds FROM (#{union_seconds("SELECT * FROM h", ["away", "who"])}) u
        GROUP BY away
        """,
        [],
        lead_ins: true
      )
      |> Map.new(&{&1.away, float(&1.seconds)})

    Map.new(aways, &{&1, Map.get(found, to_string(&1), 0.0)})
  end

  defp band_segments(turns, :uncapped) do
    """
    SELECT t.*, x.s, x.f FROM (#{turns}) t
    CROSS JOIN LATERAL (VALUES
      (started_at, ended_at),
      (first_action - interval '#{@away} seconds', first_action),
      (#{close_at()} - interval '#{@away} seconds', #{close_at()})
    ) x(s, f)
    WHERE t.interactive AND x.f > x.s
    """
  end

  defp band_segments(turns, away), do: segments(turns, away)

  @doc """
  Human prompts, short prompts (under #{@short} characters) and the
  counted waits in the filters: their count, their sum and their median in
  seconds. All
  of them come from interactive sessions only, so the prompts of a script
  do not count as human attention.
  """
  def prompts(filters) do
    [row] =
      Rollups.all(
        "session_turns",
        filters,
        """
        , w AS (
          SELECT extract(epoch FROM answer_at - ended_at)::float8 AS wait FROM rows
          WHERE #{counted_wait()}
        )
        SELECT
          (SELECT count(*) FROM rows WHERE interactive AND started_at >= $1 AND started_at < $2) AS prompts,
          (SELECT count(*) FROM rows WHERE interactive AND short AND started_at >= $1 AND started_at < $2) AS short,
          (SELECT count(*) FROM w) AS waits,
          (SELECT coalesce(sum(wait), 0) FROM w) AS wait_seconds,
          (SELECT (array_agg(wait ORDER BY wait))[count(*) / 2 + 1] FROM w) AS median
        """
      )

    %{
      prompts: row.prompts,
      short_prompts: row.short,
      waits: row.waits,
      wait_seconds: float(row.wait_seconds),
      median_wait_seconds: row.median
    }
  end

  def float(nil), do: 0.0
  def float(%Decimal{} = d), do: Decimal.to_float(d)
  def float(n), do: n * 1.0
end
