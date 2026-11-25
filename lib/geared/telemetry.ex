defmodule Geared.Telemetry do
  @moduledoc """
  Stores OTLP payloads and derives metric points and events from them.

  Attributes on the denylist (prompt text, model responses, tool arguments
  and tool output) are removed before Geared stores anything. The scrubbed
  payload is stored first and on its own, so derivation can fail on an
  unknown shape without losing data, and `derive/1` can run again later.

  The rows come from the request body before scrubbing, so a derived field
  such as a command prefix survives. A later `derive/1` from the stored
  payload cannot recover those fields.
  """

  require Logger
  alias Geared.{Normalize, Otlp, Repo}
  alias Geared.Telemetry.{Event, MetricPoint, Payload}

  @topic "telemetry"

  def topic, do: @topic

  def ingest(signal, body) when signal in ["metrics", "logs"] do
    payload = Repo.insert!(%Payload{signal: signal, body: scrub(body)})

    try do
      insert_rows(signal, body, payload.id)
      Phoenix.PubSub.broadcast(Geared.PubSub, @topic, {:ingested, signal})
    rescue
      e -> Logger.error("Could not derive payload #{payload.id}: #{Exception.message(e)}")
    end

    payload
  end

  def derive(%Payload{} = payload), do: insert_rows(payload.signal, payload.body, payload.id)

  defp insert_rows("metrics", body, payload_id) do
    body
    |> Otlp.metric_points()
    |> Enum.map(&Normalize.metric/1)
    |> insert(MetricPoint, payload_id)
  end

  defp insert_rows("logs", body, payload_id) do
    body |> Otlp.events() |> Enum.map(&Normalize.event/1) |> insert(Event, payload_id)
  end

  @doc "Inserts derived rows. Events with a known source_key are inserted once."
  def insert(rows, schema, payload_id) do
    denylist = denylist()

    Repo.transaction(fn ->
      rows
      |> Enum.map(&%{&1 | attributes: Map.drop(&1.attributes, denylist)})
      |> Enum.map(&Map.put(&1, :payload_id, payload_id))
      |> Enum.chunk_every(1000)
      |> Enum.each(&Repo.insert_all(schema, &1, on_conflict: :nothing))
    end)
  end

  @doc "The time of the last event from each agent, as a map."
  def last_seen_by_agent do
    import Ecto.Query

    from(e in Event,
      where: not is_nil(e.agent),
      group_by: e.agent,
      select: {e.agent, max(e.time)}
    )
    |> Repo.all()
    |> Map.new()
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
