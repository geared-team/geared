defmodule Geared.Ingest do
  @moduledoc """
  Receives OTLP payloads from the agents, stores them and derives activity
  rows from them.

  Geared stores only the fields of the OTLP schema, the attributes on the
  allowlist (`Geared.Ingest.Attributes`), and a log body only when it is an
  event name (`scrub/2`). Everything else, such as unknown keys, such as prompt text, tool arguments, the host name
  and error messages, is removed before Geared stores anything. The
  scrubbed payload is stored first and on its own, so derivation can fail
  on an unknown shape without losing data, and `derive/1` can run again
  later.

  The rows come from the request body before scrubbing, so a derived field
  such as a command prefix survives. The rows read only the fields of the
  schema (`Geared.Ingest.Otlp`), and `Geared.Activity.insert/3` keeps only
  the attributes on the allowlist. A later `derive/1` from the stored
  payload cannot recover those fields.

  `team` is the team of the ingest token that sent the data, or nil without
  a token. It replaces `team.name` on every row, so a client cannot claim
  another team. The payload keeps it, so `derive/1` gives the same team.
  """

  require Logger
  alias Geared.{Activity, Repo}
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest.{Attributes, Hook, Normalize, Otlp, Payload, Protobuf}

  @doc "Stores an OTLP body in the OTLP/JSON shape and derives its rows."
  def ingest(signal, body, team \\ nil) when signal in ["metrics", "logs"] do
    payload = Repo.insert!(%Payload{signal: signal, body: scrub(signal, body), team: team})

    try do
      insert_rows(signal, body, payload.id, team)
      Activity.broadcast(signal)
    rescue
      e -> Logger.error("Could not derive payload #{payload.id}: #{Exception.message(e)}")
    end

    payload
  end

  @doc "Decodes an OTLP protobuf body, then ingests it."
  def ingest_protobuf(signal, binary, team \\ nil) do
    with {:ok, body} <- Protobuf.decode(signal, binary), do: {:ok, ingest(signal, body, team)}
  end

  @doc """
  Stores the facts from an agent hook call. The hook JSON itself is not
  stored, because it has the command output. Returns the number of rows.
  """
  def hook(body, headers, team \\ nil) do
    {rows, lists} =
      body
      |> Hook.rows(headers)
      |> Enum.map(&put_team(&1, team))
      |> Enum.map(&put_session_team/1)
      |> Enum.map_reduce([], &take_skills/2)

    count = Activity.insert(Event, rows)

    Repo.insert_all("session_skills", lists,
      on_conflict: :nothing,
      conflict_target: [:session_id, :list]
    )

    if count > 0, do: Activity.broadcast("hook")
    count
  end

  # The installed skills of a session start go to `session_skills`, one row
  # for each session and list, so the skills page reads a narrow table
  # (`Geared.Analytics.Skills`). The event keeps the hashes.
  defp take_skills(%{kind: "session_config", data: %{"skills" => skills} = data} = row, lists) do
    list = :crypto.hash(:sha256, Jason.encode!(skills)) |> Base.encode16(case: :lower)

    skill_list = %{
      session_id: row.session_id,
      time: row.time,
      list: binary_part(list, 0, 16),
      skills: skills
    }

    {%{row | data: Map.delete(data, "skills")}, [skill_list | lists]}
  end

  defp take_skills(row, lists), do: {row, lists}

  # Hook processes do not always get OTEL_RESOURCE_ATTRIBUTES. The team then
  # comes from the OpenTelemetry rows of the same session.
  defp put_session_team(%{attributes: %{"team.name" => _}} = row), do: row

  defp put_session_team(row) do
    case Activity.session_team(row.session_id) do
      nil -> row
      team -> put_in(row.attributes["team.name"], team)
    end
  end

  def derive(%Payload{} = payload),
    do: insert_rows(payload.signal, payload.body, payload.id, payload.team)

  defp insert_rows(signal, body, payload_id, team) do
    {schema, rows} =
      case signal do
        "metrics" -> {MetricPoint, body |> Otlp.metric_points() |> Enum.map(&Normalize.metric/1)}
        "logs" -> {Event, body |> Otlp.events() |> Enum.map(&Normalize.event/1)}
      end

    rows = Enum.map(rows, &put_team(&1, team))
    Repo.transaction(fn -> Activity.insert(schema, rows, payload_id) end)
  end

  # The team of the token wins over the team that the client sent.
  defp put_team(row, nil), do: row
  defp put_team(row, team), do: put_in(row.attributes["team.name"], team)

  @allowed_sql "SELECT coalesce(jsonb_object_agg(key, value), '{}') FROM jsonb_each(attributes) WHERE key = ANY($1)"

  @doc """
  Removes from old rows and payloads what Geared no longer stores: the
  attributes that are not on the allowlist, and the error message of
  `api_error` rows. Geared stored them before the allowlist. It changes
  `batch` rows by ID at a time, and returns the number of changed rows of
  each table. A second run changes nothing.
  """
  def prune_stored(batch \\ 10_000) do
    keys = Attributes.keys()

    %{
      events:
        prune_rows("events", batch, fn from, to ->
          Repo.query!(
            """
            UPDATE events SET
              attributes = (#{@allowed_sql}),
              data = CASE WHEN kind = 'api_error' THEN data - 'error' ELSE data END
            WHERE id > $2 AND id <= $3
              AND (EXISTS (SELECT 1 FROM jsonb_object_keys(attributes) k WHERE k <> ALL($1))
                OR (kind = 'api_error' AND data ? 'error'))
            """,
            [keys, from, to],
            log: false
          ).num_rows
        end),
      metric_points:
        prune_rows("metric_points", batch, fn from, to ->
          Repo.query!(
            """
            UPDATE metric_points SET attributes = (#{@allowed_sql})
            WHERE id > $2 AND id <= $3
              AND EXISTS (SELECT 1 FROM jsonb_object_keys(attributes) k WHERE k <> ALL($1))
            """,
            [keys, from, to],
            log: false
          ).num_rows
        end),
      otlp_payloads:
        prune_rows("otlp_payloads", max(div(batch, 10), 1), fn from, to ->
          Repo.query!(
            "SELECT id, signal, body FROM otlp_payloads WHERE id > $1 AND id <= $2",
            [from, to],
            log: false
          ).rows
          |> Enum.count(fn [id, signal, body] ->
            scrubbed = scrub(signal, body)

            scrubbed != body and
              Repo.query!("UPDATE otlp_payloads SET body = $2 WHERE id = $1", [id, scrubbed],
                log: false
              ).num_rows == 1
          end)
        end)
    }
  end

  # Calls `fun` with each range of `batch` IDs of `table`, and sums the
  # results.
  defp prune_rows(table, batch, fun) do
    %{rows: [[first, last]]} =
      Repo.query!("SELECT coalesce(min(id), 1) - 1, coalesce(max(id), 0) FROM #{table}")

    first
    |> Stream.iterate(&(&1 + batch))
    |> Stream.take_while(&(&1 < last))
    |> Enum.sum_by(&fun.(&1, &1 + batch))
  end

  @doc """
  Keeps only what Geared stores from an OTLP body in the OTLP/JSON shape.
  The fields of the OTLP schema (`Geared.Ingest.Protobuf.fields/1`) are the
  known keys, so the JSON and the protobuf paths keep the same fields:

  - A key that the schema does not have for its message is removed, at every
    level, for example an unknown key at the top of the request body.
  - Every list of key-value pairs keeps only the attributes on the allowlist
    (`Geared.Ingest.Attributes`), at every level, also inside a
    `kvlistValue`.
  - A message field keeps only a map (or a list of maps), and a scalar
    field keeps only a scalar (or a list of scalars).
  - A log body or `eventName` stays only when it is an event name
    (`Geared.Ingest.Otlp.name?/1`), because some agents send free text there.
  """
  def scrub(signal, body), do: scrub_message(body, Protobuf.request(signal))

  defp scrub_message(%{} = map, message) do
    fields = Protobuf.fields(message)

    for {key, value} <- map,
        Map.has_key?(fields, key),
        keep_value?(key, value),
        {:ok, value} <- [scrub_field(fields[key], value)],
        into: %{},
        do: {key, value}
  end

  defp keep_value?("body", body), do: Otlp.name?(Otlp.any_value(body))
  defp keep_value?("eventName", name), do: Otlp.name?(name)
  defp keep_value?(_key, _value), do: true

  defp scrub_field({:msg, :key_value}, list) when is_list(list),
    do:
      {:ok, for(%{} = kv <- list, Attributes.keep?(kv["key"]), do: scrub_message(kv, :key_value))}

  defp scrub_field({:msg, message}, list) when is_list(list),
    do: {:ok, for(%{} = value <- list, do: scrub_message(value, message))}

  defp scrub_field({:msg, message}, %{} = value), do: {:ok, scrub_message(value, message)}
  defp scrub_field({:msg, _message}, _value), do: :drop

  defp scrub_field(_scalar, list) when is_list(list),
    do: if(Enum.all?(list, &scalar?/1), do: {:ok, list}, else: :drop)

  defp scrub_field(_scalar, value), do: if(scalar?(value), do: {:ok, value}, else: :drop)

  defp scalar?(value), do: is_binary(value) or is_number(value) or is_boolean(value)
end
