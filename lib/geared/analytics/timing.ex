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
  - Waits: from the end of a turn to the next human prompt. This is human
    response time. A wait of more than 15 minutes is time away: it adds 0
    and ends the human interval.
  - Human intervals: from a human prompt through its turn, and through the
    wait when the wait is 15 minutes or less. Only interactive sessions
    (`Geared.Analytics.Modes`) have human intervals and waits.

  A window cuts the turns and the human intervals at its start and its
  end. A prompt counts in the window of its time, and a wait in the window
  of the prompt that ends it.

  Human prompts:

  - A hook prompt (`UserPromptSubmit`) carries `prompt_origin`. Only
    `human` is human. A prompt without an origin is human (old clients).
  - When the hook prompts of a session carry a `prompt_id`, the client runs
    the hook for every typed prompt. So the prompts of that session are its
    hook prompts, and an OpenTelemetry prompt without a hook prompt of the
    same ID was not typed by a person, for example a subagent hand-back.
  - Else the prompts are the OpenTelemetry prompts, or the hook prompts
    when the session has no OpenTelemetry prompt (Cursor, OpenCode).

  The human time of a person is the union of the human intervals of all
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
  @short 20

  def short_threshold, do: @short
  def away, do: @away

  @doc """
  SQL that sums the seconds that at least one interval covers, for each
  group of `keys`, from a query `intervals` with the columns `s` and `f`
  and the keys. Sorted by start, an interval starts a new group when it
  starts after the end of the group, so touching intervals merge.
  """
  def union_seconds(intervals, keys) do
    partition = Enum.join(keys, ", ")

    """
    SELECT #{partition}, sum(extract(epoch FROM gf - gs)) AS seconds FROM (
      SELECT #{partition}, grp, min(s) AS gs, max(f) AS gf FROM (
        SELECT *, count(*) FILTER (WHERE prev IS NULL OR s > prev)
          OVER (PARTITION BY #{partition} ORDER BY s, f ROWS UNBOUNDED PRECEDING) AS grp
        FROM (
          SELECT *, max(f) OVER (PARTITION BY #{partition} ORDER BY s, f
            ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS prev
          FROM (#{intervals}) i
        ) p
      ) g
      GROUP BY #{partition}, grp
    ) m
    GROUP BY #{partition}
    """
  end

  @doc """
  SQL for the engaged spans in `rows` (`session_spans`), cut at the
  window: `s`, `f`, the `team` and `who`, the person or the session
  without one.
  """
  def human_sql do
    """
    SELECT team, coalesce(person, 'session:' || session_id) AS who, person,
      greatest(started_at, $1) AS s, least(ended_at, $2) AS f
    FROM rows WHERE true
    """
  end

  @doc """
  The human seconds in the filters: `total` sums the people, and `teams`
  sums the people of each team. A person who works for two teams counts in
  both teams, and once in the total.
  """
  def human_seconds(filters) do
    rows =
      Rollups.all(
        "session_spans",
        filters,
        """
        , h AS (#{human_sql()})
        SELECT false AS total, team, sum(seconds) AS seconds
        FROM (#{union_seconds("SELECT * FROM h", ["team", "who"])}) t GROUP BY team
        UNION ALL
        SELECT true, NULL, sum(seconds) FROM (#{union_seconds("SELECT * FROM h", ["who"])}) t
        """
      )

    %{
      total: Enum.find_value(rows, 0.0, &(&1.total && float(&1.seconds))),
      teams: for(%{total: false} = r <- rows, into: %{}, do: {r.team, float(r.seconds)})
    }
  end

  @doc """
  Human prompts, short prompts (under #{@short} characters) and the waits
  in the filters: their count, their sum and their median in seconds. All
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
          SELECT extract(epoch FROM next_at - ended_at)::float8 AS wait FROM rows
          WHERE interactive AND next_at >= $1 AND next_at < $2 AND next_at - ended_at <= interval '#{@away} seconds'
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
