defmodule Geared.Otlp do
  @moduledoc """
  Flattens OTLP/JSON export requests into rows.

  Resource attributes are merged under each data point's or log record's own
  attributes, so every row carries its full context (team, session, model).
  """

  @doc "Rows for every sum and gauge data point in an ExportMetricsServiceRequest."
  def metric_points(%{"resourceMetrics" => resource_metrics}) do
    for rm <- resource_metrics,
        resource = attributes(get_in(rm, ["resource", "attributes"])),
        sm <- Map.get(rm, "scopeMetrics", []),
        metric <- Map.get(sm, "metrics", []),
        {data, temporality} <- [number_data(metric)],
        dp <- Map.get(data, "dataPoints", []) do
      attrs = Map.merge(resource, attributes(dp["attributes"]))

      %{
        name: metric["name"],
        session_id: attrs["session.id"],
        value: number(dp["asDouble"] || dp["asInt"]) * 1.0,
        temporality: temporality,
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
      attrs = Map.merge(resource, attributes(record["attributes"]))

      %{
        name: event_name(any_value(record["body"]), attrs),
        session_id: attrs["session.id"],
        time: time(record["timeUnixNano"]) || time(record["observedTimeUnixNano"]),
        attributes: attrs
      }
    end
  end

  def events(_), do: []

  @doc "Decodes an OTLP AnyValue into a plain JSON-compatible term."
  def any_value(%{"stringValue" => v}), do: v
  def any_value(%{"boolValue" => v}), do: v
  def any_value(%{"intValue" => v}), do: number(v)
  def any_value(%{"doubleValue" => v}), do: number(v)
  def any_value(%{"bytesValue" => v}), do: v
  def any_value(%{"arrayValue" => a}), do: Enum.map(Map.get(a, "values", []), &any_value/1)
  def any_value(%{"kvlistValue" => kv}), do: attributes(Map.get(kv, "values", []))
  def any_value(_), do: nil

  defp attributes(nil), do: %{}
  defp attributes(list), do: Map.new(list, &{&1["key"], any_value(&1["value"])})

  defp number_data(%{"sum" => sum}), do: {sum, sum["aggregationTemporality"]}
  defp number_data(%{"gauge" => gauge}), do: {gauge, nil}
  defp number_data(_), do: {%{}, nil}

  defp event_name(body, _attrs) when is_binary(body), do: body
  defp event_name(_body, attrs), do: attrs["event.name"] || "unknown"

  defp number(v) when is_number(v), do: v

  defp number(v) when is_binary(v) do
    case Integer.parse(v) do
      {int, ""} -> int
      _ -> elem(Float.parse(v), 0)
    end
  end

  defp number(nil), do: 0

  defp time(nil), do: nil

  defp time(nanos) do
    case number(nanos) do
      0 -> nil
      n -> DateTime.from_unix!(div(n, 1000), :microsecond)
    end
  end
end
