defmodule Geared.Activity.SessionDevices do
  @moduledoc """
  The latest event and receipt per session, agent and source. Host names
  can change or repeat. Only a CLI installation ID identifies an installation.
  """
  alias Geared.Activity.{Event, SessionFacts}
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
        (session_id, agent, source, device_key, hostname, client_version, time, received_at, error_code, error_at)
      SELECT session_id, agent, source, device_key,
        (array_agg(hostname ORDER BY time DESC) FILTER (WHERE hostname IS NOT NULL))[1],
        (array_agg(data->>'client_version' ORDER BY time DESC))[1],
        max(time), max(received_at),
        (array_agg(data->>'send_error' ORDER BY error_at DESC NULLS LAST))[1], max(error_at)
      FROM devices WHERE device_key IS NOT NULL
      GROUP BY 1,2,3,4 ORDER BY 1,2,3,4
      ON CONFLICT (session_id, agent, source, device_key) DO UPDATE SET
        hostname = CASE WHEN excluded.time >= d.time THEN coalesce(excluded.hostname,d.hostname) ELSE d.hostname END,
        client_version = CASE WHEN excluded.time >= d.time THEN excluded.client_version ELSE d.client_version END,
        time = greatest(excluded.time,d.time),
        received_at = greatest(excluded.received_at,d.received_at),
        error_code = CASE WHEN d.error_at IS NULL OR excluded.error_at > d.error_at THEN excluded.error_code ELSE d.error_code END,
        error_at = greatest(d.error_at,excluded.error_at)
      """,
      [ids]
    )
  end

  def for_session(ids) do
    Repo.query!(
      """
      SELECT DISTINCT hostname, CASE WHEN device_key NOT LIKE 'host:%' THEN device_key END AS device_id
      FROM session_devices WHERE session_id = ANY($1)
      ORDER BY 1, 2
      """,
      [ids]
    ).rows
  end

  def health(filters) do
    access =
      if filters[:person] do
        candidates = "SELECT session_id FROM facts WHERE coalesce(otel_person, person) = $5"
        "AND d.session_id NOT IN (#{Query.conflicting_sessions_sql(candidates, "$5")})"
      end

    Repo.query!(
      """
      WITH devices AS (
        SELECT * FROM session_devices WHERE time >= $1 AND time < $2 AND ($3::text IS NULL OR agent = $3)
      ), facts AS (#{SessionFacts.merged_sql("SELECT session_id FROM devices")})
      SELECT d.agent, d.source, d.device_key,
        (array_agg(d.hostname ORDER BY d.time DESC) FILTER (WHERE d.hostname IS NOT NULL))[1],
        (array_agg(d.client_version ORDER BY d.time DESC))[1],
        max(d.time), max(d.received_at),
        (array_agg(d.error_code ORDER BY d.error_at DESC NULLS LAST))[1], max(d.error_at)
      FROM devices d JOIN facts f USING(session_id)
      WHERE ($4::text[] IS NULL OR lower(coalesce(f.otel_team,f.team)) = ANY($4))
        AND ($5::text IS NULL OR coalesce(f.otel_person,f.person) = $5)
        #{access}
      GROUP BY 1,2,3 ORDER BY max(d.received_at) DESC, 1,2,3
      """,
      [filters.since, filters.until, filters[:agent], Query.team_keys(filters), filters[:person]]
    ).rows
    |> Enum.map(fn [agent, source, key, host, version, time, received, error, error_at] ->
      %{
        agent: agent,
        source: source,
        id: unless(String.starts_with?(key, "host:"), do: key),
        hostname: host,
        version: version,
        time: time,
        received: received,
        error: error,
        error_at: error_at
      }
    end)
  end
end
