defmodule Geared.Analytics.ActivityCalendar do
  @moduledoc """
  Agent time and human time by weekday and hour of day, in the dashboard
  time zone, for the activity calendar of the usage page.

  - Agent time: for each session and hour, the time from its first to its
    last row in that hour (`session_hours`). All sessions count,
    interactive and autonomous. Parallel sessions add up.
  - Human steering: the waits before the prompts, the wait segments of
    `Geared.Analytics.Timing.segments/2` (from the end of a turn to the
    human action that answers it, when that is 15 minutes or less), cut
    at the window and at each hour. The time of a person is the union of
    their parallel sessions in each hour, and a cell sums the people. The
    time while the agent runs is not in this layer: it is agent time.
  - Overnight and weekend agent time: the share of agent time on Saturday
    and Sunday, and before 08:00 or from 20:00 on the other days.

  The view follows the minimum group of the page
  (`Geared.Analytics.Privacy.withheld?/1`). There is no calendar of one
  person.
  """

  alias Geared.{Analytics, Rollups}
  alias Geared.Analytics.Timing

  @doc """
  The cells of the filters: maps from `{weekday, hour}` (ISO weekday 1 to 7,
  hour 0 to 23) to seconds, for `agent` and `human`.
  """
  def calendar(filters) do
    tz = Analytics.timezone()

    # The two queries take about the same time, so they run at the same time.
    agent =
      Task.async(fn ->
        Rollups.all(
          "session_hours",
          filters,
          """
          SELECT extract(isodow FROM (hour AT TIME ZONE 'UTC') AT TIME ZONE $9)::int AS dow,
            extract(hour FROM (hour AT TIME ZONE 'UTC') AT TIME ZONE $9)::int AS hod,
            sum(extract(epoch FROM last - first))::float8 AS seconds
          FROM rows WHERE events > 0 GROUP BY 1, 2
          """,
          [tz],
          hours: true
        )
      end)

    # Each wait cut at the window and at the UTC hours it covers. The times are UTC
    # without a zone. UTC hour edges are hour edges in the dashboard time
    # zone (whole-hour offsets only).
    cells = """
    SELECT who, extract(isodow FROM (hs AT TIME ZONE 'UTC') AT TIME ZONE $9)::int AS dow,
      extract(hour FROM (hs AT TIME ZONE 'UTC') AT TIME ZONE $9)::int AS hod,
      greatest(h.s, hs) AS s, least(h.f, hs + interval '1 hour') AS f
    FROM w h CROSS JOIN LATERAL generate_series(date_trunc('hour', h.s), h.f, interval '1 hour') hs
    WHERE h.f > h.s AND hs < h.f
    """

    human =
      Task.async(fn ->
        Rollups.all(
          "session_turns",
          filters,
          """
          , w AS (
            SELECT coalesce(person, 'session:' || session_id) AS who,
              greatest(s, $1::timestamp) AS s, least(f, $2::timestamp) AS f
            FROM (#{Timing.segments("SELECT * FROM rows WHERE answer_at > $1 AND ended_at < $2")}) g
            WHERE kind = 'wait'
          ), c AS (#{cells})
          SELECT dow, hod, sum(seconds)::float8 AS seconds
          FROM (#{Timing.union_seconds("SELECT * FROM c", ["who", "dow", "hod"])}) u
          GROUP BY 1, 2
          """,
          [tz]
        )
      end)

    %{agent: cells(Task.await(agent, :infinity)), human: cells(Task.await(human, :infinity))}
  end

  defp cells(rows), do: Map.new(rows, &{{&1.dow, &1.hod}, &1.seconds || 0.0})

  @doc "Whether a cell is overnight or weekend: Saturday, Sunday, or outside 08:00 to 20:00."
  def off_hours?({dow, hod}), do: dow >= 6 or hod < 8 or hod >= 20

  @doc "The share of the seconds in `cells` that are overnight or weekend, or nil without time."
  def off_hours_share(cells) do
    total = cells |> Map.values() |> Enum.sum()
    off = for {cell, s} <- cells, off_hours?(cell), reduce: 0.0, do: (acc -> acc + s)
    if total > 0, do: off / total
  end
end
