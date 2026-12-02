defmodule Geared.Ingest.Otlp do
  @moduledoc """
  Flattens OTLP/JSON export requests into rows.

  Resource attributes are merged under each data point's or log record's own
  attributes, so every row carries its full context (team, session, model).
  """

  @doc """
  Rows for every sum, gauge and histogram data point in an
  ExportMetricsServiceRequest. A histogram point stores its sum as `value`
  and its count as `count`.
  """
  def metric_points(%{"resourceMetrics" => resource_metrics}) do
    for rm <- resource_metrics,
        resource = attributes(get_in(rm, ["resource", "attributes"])),
        sm <- Map.get(rm, "scopeMetrics", []),
        metric <- Map.get(sm, "metrics", []),
        {instrument, data} <- [instrument(metric)],
        dp <- Map.get(data, "dataPoints", []) do
      attrs = resource |> Map.merge(attributes(dp["attributes"])) |> common()

      %{
        name: metric["name"],
        instrument: instrument,
        session_id: session_id(attrs),
        value: number(dp["asDouble"] || dp["asInt"] || dp["sum"]) * 1.0,
        count: if(instrument == "histogram", do: number(dp["count"]) * 1.0),
        temporality: data["aggregationTemporality"],
        start_time: time(dp["startTimeUnixNano"]),
        time: time(dp["timeUnixNano"]),
        attributes: attrs
      }
    end
  end

  def metric_points(_), do: []

  @doc "Rows for every log record in an ExportLogsServiceRequest."
  def events(%{"resourceLogs" => resource_logs}) do
    for rl <- resource_logs,
        resource = attributes(get_in(rl, ["resource", "attributes"])),
        sl <- Map.get(rl, "scopeLogs", []),
        record <- Map.get(sl, "logRecords", []) do
      attrs = resource |> Map.merge(attributes(record["attributes"])) |> common()

      %{
        name: event_name(any_value(record["body"]), record["eventName"], attrs),
        session_id: session_id(attrs),
        time: time(record["timeUnixNano"]) || time(record["observedTimeUnixNano"]),
        attributes: attrs
      }
    end
  end

  def events(_), do: []

  @doc """
  Decodes an OTLP AnyValue into a plain JSON-compatible term. A
  `kvlistValue` keeps only the keys on the allowlist
  (`Geared.Ingest.Attributes`), as in `Geared.Ingest.scrub/2`.
  """
  def any_value(%{"stringValue" => v}), do: v
  def any_value(%{"boolValue" => v}), do: v
  def any_value(%{"intValue" => v}), do: number(v)
  def any_value(%{"doubleValue" => v}), do: number(v)
  def any_value(%{"bytesValue" => v}), do: v
  def any_value(%{"arrayValue" => a}), do: Enum.map(Map.get(a, "values", []), &any_value/1)

  def any_value(%{"kvlistValue" => kv}),
    do: kv |> Map.get("values", []) |> attributes() |> Geared.Ingest.Attributes.take()

  def any_value(_), do: nil

  defp attributes(nil), do: %{}
  defp attributes(list), do: Map.new(list, &{&1["key"], any_value(&1["value"])})

  defp instrument(%{"sum" => data}), do: {"sum", data}
  defp instrument(%{"gauge" => data}), do: {"gauge", data}
  defp instrument(%{"histogram" => data}), do: {"histogram", data}
  defp instrument(%{"exponentialHistogram" => data}), do: {"histogram", data}
  defp instrument(_), do: {"unsupported", %{}}

  # Cursor puts its prefix on keys that the other agents send without one.
  # The common key gets the value, so the session and the person of a row
  # have one rule for every agent. A common key that the row already has wins.
  @common %{
    "cursor.conversation.id" => "conversation.id",
    "cursor.user.email" => "user.email",
    "cursor.user.account_id" => "user.account_id",
    "cursor.user.id" => "user.id"
  }

  defp common(attrs) do
    for {from, to} <- @common, Map.has_key?(attrs, from), reduce: attrs do
      acc -> Map.put_new(acc, to, attrs[from])
    end
  end

  # Claude Code sends `session.id`. Codex and Cursor send `conversation.id`.
  defp session_id(attrs), do: attrs["session.id"] || attrs["conversation.id"]

  # Claude Code puts the event name in the body. Codex puts it in the
  # `event.name` attribute and sends some log lines with free text as the
  # body. Free text is not a name: it can be long or hold private data.
  defp event_name(body, event_name, attrs) do
    Enum.find([body, event_name, attrs["event.name"]], "log", &name?/1)
  end

  @doc "Whether a value is an event name and not free text."
  def name?(v), do: is_binary(v) and v =~ ~r/^[A-Za-z0-9_.:-]{1,200}$/

  @doc "Reads a number that OTLP/JSON may send as a number or as a string."
  def number(v) when is_number(v), do: v

  def number(v) when is_binary(v) do
    case Integer.parse(v) do
      {int, ""} -> int
      _ -> elem(Float.parse(v), 0)
    end
  end

  def number(nil), do: 0

  defp time(nil), do: nil

  defp time(nanos) do
    case number(nanos) do
      0 -> nil
      n -> DateTime.from_unix!(div(n, 1000), :microsecond)
    end
  end
end
