defmodule Geared.Analytics.Timing do
  @moduledoc """
  The timing of each session, and the human time of each person. Every page
  that shows human time, waits or agent hours reads it from here. Geared
  computes it from the raw rows at query time, so a change of these rules
  also changes the history.

  For each session, from its rows in the window:

  - Wall clock: from the first to the last event.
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
    (`Geared.Analytics.Modes`) have human intervals and waits. The engaged
    spans of a session are its human intervals, merged.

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
  their sessions (`people_seconds/1`), so two parallel sessions count once.
  The human time of a team is the sum over its people. A session without a
  person counts alone. Claude Code also measures keyboard time
  (`active_time` of type `user`). It is far smaller than the time a person
  spends with an agent, so it is a detail, not human time.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event
  alias Geared.Analytics.Modes

  @away 15 * 60
  @short 20

  def short_threshold, do: @short

  @doc """
  One map for each session with a row in the filters: `session_id`,
  `person`, `team`, `mode`, `first` and `last` (wall clock), `turns` and
  `human` (lists of `{start, finish}`), `waits` (seconds), `prompts`
  and `short_prompts` (human prompts under #{@short} characters).

  Only the rows inside the window count. Times are local, in the dashboard
  time zone, so pages can cut them at local midnight. An interval over a
  change to or from daylight saving time is one hour off.
  """
  def load(filters) do
    # A subagent thread is part of its main session (`Query.threads/1`).
    owners =
      from(e in Event,
        where: not is_nil(e.session_id) and not is_nil(e.kind),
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

    ids = Map.keys(owners)
    modes = Modes.of(ids)

    ids
    |> cycles(filters)
    |> Enum.group_by(&hd/1, &tl/1)
    |> Enum.map(fn {id, rows} ->
      owners[id]
      |> Map.merge(%{session_id: id, mode: modes[id]})
      |> Map.merge(session(rows, modes[id]))
    end)
  end

  # One row for each human prompt of each session, and one row for the rows
  # before the first human prompt (cycle 0): `[session_id, cycle, prompt,
  # first_stop, first, last, short]`. A turn end and a prompt in the same
  # second keep that order, because hook times have whole seconds.
  defp cycles([], _filters), do: []

  defp cycles(ids, filters) do
    Repo.query!(
      """
      SELECT session_id, cycle, min(local) FILTER (WHERE human), min(local) FILTER (WHERE stop),
        min(local), max(local), bool_or(human AND short)
      FROM (
        SELECT session_id, local, short, human, stop,
          count(*) FILTER (WHERE human)
            OVER (PARTITION BY session_id ORDER BY time, stop DESC, human DESC ROWS UNBOUNDED PRECEDING)
            AS cycle
        FROM (
          SELECT session_id, time, (time AT TIME ZONE 'UTC') AT TIME ZONE $5 AS local,
            (data->>'prompt_length')::int < $4 AS short,
            kind = 'turn_end' AND coalesce((data->>'background_tasks')::int, 0) = 0 AS stop,
            CASE
              WHEN bool_or(kind = 'turn_start' AND data ? 'prompt_id') OVER w
                THEN kind = 'turn_start' AND coalesce(data->>'prompt_origin', 'human') = 'human'
              WHEN bool_or(kind = 'prompt') OVER w THEN kind = 'prompt'
              ELSE kind = 'turn_start'
            END AS human
          FROM events
          WHERE session_id = ANY($1) AND time >= $2 AND time < $3 AND kind IS NOT NULL
          WINDOW w AS (PARTITION BY session_id)
        ) e
      ) c
      GROUP BY session_id, cycle
      ORDER BY session_id, cycle
      """,
      [ids, filters.since, filters.until, @short, Geared.Analytics.timezone()]
    ).rows
  end

  defp session(rows, mode) do
    first = rows |> Enum.map(&Enum.at(&1, 3)) |> Enum.min(NaiveDateTime)
    last = rows |> Enum.map(&Enum.at(&1, 4)) |> Enum.max(NaiveDateTime)

    prompted =
      for [cycle, prompt, stop, _first, final, short] <- rows,
          cycle > 0,
          do: {prompt, stop || final, short}

    nexts = prompted |> Enum.drop(1) |> Enum.map(&elem(&1, 0)) |> Kernel.++([nil])

    turns =
      for {{prompt, finish, _}, next} <- Enum.zip(prompted, nexts) do
        wait = if next, do: diff(next, finish)

        if wait && wait <= @away,
          do: {{prompt, finish}, {prompt, next}, wait},
          else: {{prompt, finish}, {prompt, finish}, nil}
      end

    interactive = mode == :interactive

    %{
      first: first,
      last: last,
      turns: Enum.map(turns, &elem(&1, 0)),
      human: if(interactive, do: turns |> Enum.map(&elem(&1, 1)) |> merge(), else: []),
      waits: if(interactive, do: for({_, _, w} <- turns, w, do: w), else: []),
      prompts: length(prompted),
      short_prompts: Enum.count(prompted, &elem(&1, 2))
    }
  end

  @doc """
  The human seconds of these sessions: for each person, the union of the
  human intervals of their sessions, summed over the people.
  """
  def people_seconds(sessions) do
    sessions
    |> Enum.group_by(&(&1.person || {:session, &1.session_id}), & &1.human)
    |> Enum.sum_by(fn {_person, intervals} -> intervals |> Enum.concat() |> seconds() end)
  end

  @doc "The seconds that at least one interval covers."
  def seconds(intervals) do
    intervals |> merge() |> Enum.sum_by(fn {s, f} -> diff(f, s) end)
  end

  @doc """
  Merges overlapping and touching intervals. Sorted by start, an interval
  starts a new group when it starts after the end of the group.
  """
  def merge(intervals) do
    intervals
    |> Enum.sort_by(&elem(&1, 0), NaiveDateTime)
    |> Enum.reduce([], fn
      {s, f}, [{gs, gf} | rest] = groups ->
        if NaiveDateTime.compare(s, gf) == :gt,
          do: [{s, f} | groups],
          else: [{gs, later(gf, f)} | rest]

      interval, [] ->
        [interval]
    end)
    |> Enum.reverse()
  end

  defp later(a, b), do: Enum.max([a, b], NaiveDateTime)

  defp diff(a, b), do: NaiveDateTime.diff(a, b, :millisecond) / 1000
end
