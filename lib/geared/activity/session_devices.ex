defmodule Geared.Activity.SessionDevices do
  @moduledoc """
  The latest event and receipt per session, agent and source. Host names
  can change or repeat. Only a CLI installation ID identifies an installation.
  """
  import Ecto.Query
  alias Geared.Activity.{Event, MetricPoint, SessionFacts}
  alias Geared.Analytics.Query
  alias Geared.Repo

  def record(schema, ids) do
    table = schema.__schema__(:source)
    data = if schema == Event, do: "e.data", else: "NULL::jsonb"

    Repo.query!(
      """
      WITH inputs AS (
        SELECT e.session_id, coalesce(e.agent, 'unknown') AS agent, e.source, e.time,
          e.attributes->>'host.name' AS hostname, #{data} AS data,
          coalesce(p.inserted_at, statement_timestamp() AT TIME ZONE 'UTC') AS received_at
        FROM #{table} e LEFT JOIN otlp_payloads p ON p.id = e.payload_id
        WHERE e.id = ANY($1) AND e.session_id IS NOT NULL
      ), devices AS (
        SELECT *, coalesce(data->>'device_id', 'host:' || hostname) AS device_key,
          to_timestamp((data->>'send_error_at')::bigint / 1000.0) AT TIME ZONE 'UTC' AS error_at
        FROM inputs
      )
      INSERT INTO session_devices AS d
        (session_id, agent, source, device_key, hostname, client_version, time, received_at, error_code, error_at, queue_snapshot)
      SELECT session_id, agent, source, device_key,
        (array_agg(hostname ORDER BY time DESC) FILTER (WHERE hostname IS NOT NULL))[1],
        (array_agg(data->>'client_version' ORDER BY time DESC))[1],
        max(time), max(received_at),
        (array_agg(data->>'send_error' ORDER BY error_at DESC NULLS LAST))[1], max(error_at),
        (array_agg(data->'queue_snapshot' ORDER BY received_at DESC))[1]
      FROM devices WHERE device_key IS NOT NULL
      GROUP BY 1,2,3,4 ORDER BY 1,2,3,4
      ON CONFLICT (session_id, agent, source, device_key) DO UPDATE SET
        hostname = CASE WHEN excluded.time >= d.time THEN coalesce(excluded.hostname,d.hostname) ELSE d.hostname END,
        client_version = CASE WHEN excluded.time >= d.time THEN excluded.client_version ELSE d.client_version END,
        time = greatest(excluded.time,d.time),
        queue_snapshot = CASE WHEN excluded.received_at >= d.received_at THEN excluded.queue_snapshot ELSE d.queue_snapshot END,
        received_at = greatest(excluded.received_at,d.received_at),
        error_code = CASE WHEN d.error_at IS NULL OR excluded.error_at > d.error_at THEN excluded.error_code ELSE d.error_code END,
        error_at = greatest(d.error_at,excluded.error_at)
      """,
      [ids]
    )
  end

  # An acknowledged hook can carry a new queue report after a lost response.
  def refresh_reports(rows) do
    reports =
      for %{data: %{"queue_snapshot" => snapshot, "device_id" => device}} = row <- rows do
        %{
          device: device,
          agent: row.agent || "unknown",
          session: row.session_id,
          snapshot: snapshot
        }
      end

    if reports != [] do
      latest = reports |> Enum.reverse() |> Enum.uniq_by(&{&1.device, &1.agent, &1.session})
      types = %{device: :string, agent: :string, session: :string, snapshot: :map}

      from(d in "session_devices",
        join: r in values(latest, types),
        on: d.session_id == r.session and d.device_key == r.device and d.agent == r.agent,
        where:
          d.source == "hook" and fragment("? IS DISTINCT FROM ?", d.queue_snapshot, r.snapshot),
        update: [
          set: [
            queue_snapshot: r.snapshot,
            received_at: fragment("statement_timestamp() AT TIME ZONE 'UTC'")
          ]
        ]
      )
      |> Repo.update_all([])
    end
  end

  def for_session(ids) do
    from(d in "session_devices",
      where: d.session_id in ^ids,
      distinct: true,
      select: [
        d.hostname,
        selected_as(
          fragment("CASE WHEN ? NOT LIKE 'host:%' THEN ? END", d.device_key, d.device_key),
          :device_id
        )
      ],
      order_by: [d.hostname, selected_as(:device_id)]
    )
    |> Repo.all()
  end

  def health(filters, limit \\ nil) do
    access =
      if filters[:person] do
        candidates = "SELECT session_id FROM facts WHERE coalesce(otel_person, person) = $5"
        "AND d.session_id NOT IN (#{Query.conflicting_sessions_sql(candidates, "$5")})"
      end

    rows =
      Repo.query!(
        """
        WITH devices AS (
          SELECT * FROM session_devices WHERE time >= $1 AND time < $2 AND ($3::text IS NULL OR agent = $3)
        ), facts AS (#{SessionFacts.merged_sql("SELECT session_id FROM devices")})
          SELECT d.agent, d.source, d.device_key,
            (array_agg(d.hostname ORDER BY d.time DESC, d.received_at DESC, d.id DESC)
              FILTER (WHERE d.hostname IS NOT NULL))[1] AS hostname,
            (array_agg(d.client_version ORDER BY d.time DESC, d.received_at DESC, d.id DESC))[1] AS version,
            max(d.time) AS time, max(d.received_at) AS received,
            (array_agg(d.error_code ORDER BY d.error_at DESC NULLS LAST))[1] AS error,
            max(d.error_at) AS error_at,
            (array_agg(d.queue_snapshot ORDER BY d.received_at DESC, d.id DESC))[1] AS snapshot,
            (array_agg(d.session_id ORDER BY d.time DESC, d.received_at DESC, d.id DESC))[1] AS session_id
          FROM devices d JOIN facts f USING(session_id)
          WHERE ($4::text[] IS NULL OR lower(coalesce(f.otel_team,f.team)) = ANY($4))
            AND ($5::text IS NULL OR coalesce(f.otel_person,f.person) = $5)
            #{access}
          GROUP BY 1,2,3 ORDER BY received DESC, 1,2,3 LIMIT $6
        """,
        [
          filters.since,
          filters.until,
          filters[:agent],
          Query.team_keys(filters),
          filters[:person],
          limit
        ]
      ).rows

    signals = signals(Enum.map(rows, &List.last/1), filters)

    Enum.map(rows, fn [
                        agent,
                        source,
                        key,
                        host,
                        version,
                        time,
                        received,
                        error,
                        error_at,
                        snapshot,
                        session
                      ] ->
      other = if source == "hook", do: "otel", else: "hook"

      %{
        agent: agent,
        paired?: MapSet.member?(signals, {session, agent, other}),
        source: source,
        id: unless(String.starts_with?(key, "host:"), do: key),
        hostname: host,
        version: version,
        time: time,
        received: received,
        snapshot: snapshot,
        error: error,
        error_at: error_at
      }
    end)
  end

  defp signals([], _filters), do: MapSet.new()

  defp signals(ids, filters) do
    events = signals_query(Event, ids, filters)
    metrics = signals_query(MetricPoint, ids, filters)
    events |> union(^metrics) |> Repo.all() |> MapSet.new()
  end

  defp signals_query(schema, ids, filters) do
    from e in schema,
      where: e.session_id in ^ids and e.time >= ^filters.since and e.time < ^filters.until,
      select: {e.session_id, e.agent, e.source}
  end
end
