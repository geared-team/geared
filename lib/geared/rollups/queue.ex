defmodule Geared.Rollups.Queue do
  @moduledoc "Queues full sessions and changed hours for the rollup worker."

  import Ecto.Query
  alias Geared.Repo

  def enqueue([]), do: :ok

  def enqueue(session_ids) do
    ids = Enum.uniq(session_ids)

    rows =
      from id in fragment("SELECT unnest(?::text[]) AS session_id", ^ids),
        select: %{session_id: id.session_id}

    Repo.insert_all("rollup_queue", rows)
    :ok
  end

  # A price change affects the token breakdown even for a positive reported cost.
  # Never replace a stored hour after retention deleted any of its requests.
  def enqueue_prices(limit) do
    hours =
      from e in Geared.Activity.Event,
        where: e.kind == "request" and not is_nil(e.session_id) and e.time >= ^limit,
        group_by: [e.session_id, fragment("date_trunc('hour', ?)", e.time)],
        select: %{
          session_id: e.session_id,
          hour: fragment("date_trunc('hour', ?)", e.time),
          requests: count()
        }

    changes =
      from r in subquery(hours),
        join: h in "session_hours",
        on: h.session_id == r.session_id and h.hour == r.hour and h.requests == r.requests,
        select: %{
          session_id: r.session_id,
          hour: r.hour,
          kinds: fragment("ARRAY['reprice']::text[]")
        }

    {count, _} = Repo.insert_all("rollup_changes", changes, timeout: :infinity)
    count
  end

  def enqueue_inserted(rows, changed) do
    enqueue(changed)
    full = MapSet.new(changed)

    rows
    |> Enum.reject(&(is_nil(&1.session_id) or MapSet.member?(full, &1.session_id)))
    |> Enum.group_by(&{&1.session_id, Geared.Rollups.floor_hour(&1.time)}, &Map.get(&1, :kind))
    |> Enum.map(fn {{id, hour}, kinds} ->
      %{session_id: id, hour: DateTime.to_naive(hour), kinds: Enum.uniq(kinds) -- [nil]}
    end)
    |> Enum.chunk_every(10000)
    |> Enum.each(&Repo.insert_all("rollup_changes", &1))
  end

  def take(limit) do
    # Older workers compact several hours into one dirty_since value. Treat
    # their remaining entries as full refreshes during a rolling upgrade.
    %{rows: rows} =
      Repo.query!(
        """
        WITH pending AS (
          SELECT session_id, min(id) AS first_id,
            CASE WHEN bool_and(dirty_since IS NOT NULL) THEN min(dirty_since) END AS since
          FROM rollup_queue GROUP BY session_id
        ), batch AS (
          SELECT session_id FROM (
            SELECT session_id, first_id FROM pending
            UNION ALL
            (SELECT c.session_id, c.id FROM rollup_changes c
             WHERE NOT EXISTS (SELECT FROM rollup_changes earlier
               WHERE earlier.session_id = c.session_id AND earlier.id < c.id)
             ORDER BY c.id LIMIT $1)
          ) q GROUP BY session_id ORDER BY min(first_id) LIMIT $1
        ), compact AS (
          UPDATE rollup_queue q SET dirty_since = p.since FROM pending p
          WHERE q.id = p.first_id AND q.dirty_since IS DISTINCT FROM p.since
            AND q.session_id NOT IN (SELECT session_id FROM batch)
        ), full_rows AS (
          DELETE FROM rollup_queue q USING pending p
          WHERE q.session_id = p.session_id
            AND (q.id <> p.first_id OR q.session_id IN (SELECT session_id FROM batch))
          RETURNING q.session_id
        ), changes AS (
          DELETE FROM rollup_changes WHERE session_id IN (SELECT session_id FROM batch)
          RETURNING session_id, hour, kinds
        )
        SELECT DISTINCT session_id, NULL::timestamp, NULL::text[] FROM full_rows JOIN batch USING (session_id)
        UNION ALL
        SELECT session_id, hour, coalesce(array_agg(DISTINCT kind) FILTER (WHERE kind IS NOT NULL), ARRAY[]::text[])
        FROM changes LEFT JOIN LATERAL unnest(kinds) kind ON true GROUP BY session_id, hour
        """,
        [limit]
      )

    rows
  end
end
