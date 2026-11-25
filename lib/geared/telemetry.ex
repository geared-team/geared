defmodule Geared.Telemetry do
  @moduledoc """
  Stores OTLP payloads and derives metric points and events from them.

  The raw payload is stored first and on its own. Derivation can fail on an
  unknown shape without losing the data, and `derive/1` can run again later.
  """

  require Logger

  alias Geared.{Otlp, Repo}
  alias Geared.Telemetry.{Event, MetricPoint, Payload}

  @topic "telemetry"

  def topic, do: @topic

  def ingest(signal, body) when signal in ["metrics", "logs"] do
    payload = Repo.insert!(%Payload{signal: signal, body: body})

    try do
      derive(payload)
      Phoenix.PubSub.broadcast(Geared.PubSub, @topic, {:ingested, signal})
    rescue
      e -> Logger.error("Could not derive payload #{payload.id}: #{Exception.message(e)}")
    end

    payload
  end

  def derive(%Payload{signal: "metrics"} = payload) do
    insert_rows(MetricPoint, Otlp.metric_points(payload.body), payload.id)
  end

  def derive(%Payload{signal: "logs"} = payload) do
    insert_rows(Event, Otlp.events(payload.body), payload.id)
  end

  defp insert_rows(schema, rows, payload_id) do
    Repo.transaction(fn ->
      rows
      |> Enum.map(&Map.put(&1, :payload_id, payload_id))
      |> Enum.chunk_every(1000)
      |> Enum.each(&Repo.insert_all(schema, &1))
    end)
  end
end
