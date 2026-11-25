defmodule Geared.Ingest do
  @moduledoc """
  Receives OTLP payloads from the agents, stores them and derives activity
  rows from them.

  Attributes on the denylist (prompt text, model responses, tool arguments
  and tool output) are removed before Geared stores anything. The scrubbed
  payload is stored first and on its own, so derivation can fail on an
  unknown shape without losing data, and `derive/1` can run again later.

  The rows come from the request body before scrubbing, so a derived field
  such as a command prefix survives. A later `derive/1` from the stored
  payload cannot recover those fields.
  """

  require Logger
  alias Geared.{Activity, Repo}
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest.{Hook, Normalize, Otlp, Payload, Protobuf}

  @doc "Stores an OTLP body in the OTLP/JSON shape and derives its rows."
  def ingest(signal, body) when signal in ["metrics", "logs"] do
    payload = Repo.insert!(%Payload{signal: signal, body: scrub(body)})

    try do
      insert_rows(signal, body, payload.id)
      Activity.broadcast(signal)
    rescue
      e -> Logger.error("Could not derive payload #{payload.id}: #{Exception.message(e)}")
    end

    payload
  end

  @doc "Decodes an OTLP protobuf body, then ingests it."
  def ingest_protobuf(signal, binary) do
    with {:ok, body} <- Protobuf.decode(signal, binary), do: {:ok, ingest(signal, body)}
  end

  @doc """
  Stores the facts from an agent hook call. The hook JSON itself is not
  stored, because it has the command output. Returns the number of rows.
  """
  def hook(body, headers) do
    rows = body |> Hook.rows(headers) |> Enum.map(&put_session_team/1)
    count = Activity.insert(Event, rows)
    if count > 0, do: Activity.broadcast("hook")
    count
  end

  # Hook processes do not always get OTEL_RESOURCE_ATTRIBUTES. The team then
  # comes from the OpenTelemetry rows of the same session.
  defp put_session_team(%{attributes: %{"team.name" => _}} = row), do: row

  defp put_session_team(row) do
    case Activity.session_team(row.session_id) do
      nil -> row
      team -> put_in(row.attributes["team.name"], team)
    end
  end

  def derive(%Payload{} = payload), do: insert_rows(payload.signal, payload.body, payload.id)

  defp insert_rows(signal, body, payload_id) do
    {schema, rows} =
      case signal do
        "metrics" -> {MetricPoint, body |> Otlp.metric_points() |> Enum.map(&Normalize.metric/1)}
        "logs" -> {Event, body |> Otlp.events() |> Enum.map(&Normalize.event/1)}
      end

    Repo.transaction(fn -> Activity.insert(schema, rows, payload_id) end)
  end

  @doc "Removes denylisted attributes at every level of an OTLP body."
  def scrub(%{} = map) do
    Map.new(map, fn
      {"attributes", list} when is_list(list) ->
        {"attributes", Enum.reject(list, &(&1["key"] in denylist())) |> Enum.map(&scrub/1)}

      {key, value} ->
        {key, scrub(value)}
    end)
  end

  def scrub(list) when is_list(list), do: Enum.map(list, &scrub/1)
  def scrub(value), do: value

  defp denylist, do: Application.fetch_env!(:geared, :attribute_denylist)
end
