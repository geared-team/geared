defmodule Geared.Ingest.Protobuf do
  @moduledoc """
  Decodes OTLP protobuf export requests into the OTLP/JSON map shape.

  The output follows the OTLP/JSON encoding: lowerCamelCase keys, 64-bit
  integers as strings, enums as integers, trace and span IDs as hex and
  `bytesValue` as base64. `Geared.Ingest.Otlp` then reads both encodings the same way.

  Only the metrics and logs messages are in the schema. Unknown fields are
  skipped, as protobuf requires.
  """

  import Bitwise

  @schema %{
    metrics_request: %{1 => {"resourceMetrics", {:msg, :resource_metrics}, :repeated}},
    logs_request: %{1 => {"resourceLogs", {:msg, :resource_logs}, :repeated}},
    resource_metrics: %{
      1 => {"resource", {:msg, :resource}, :single},
      2 => {"scopeMetrics", {:msg, :scope_metrics}, :repeated},
      3 => {"schemaUrl", :string, :single}
    },
    resource_logs: %{
      1 => {"resource", {:msg, :resource}, :single},
      2 => {"scopeLogs", {:msg, :scope_logs}, :repeated},
      3 => {"schemaUrl", :string, :single}
    },
    resource: %{
      1 => {"attributes", {:msg, :key_value}, :repeated},
      2 => {"droppedAttributesCount", :uint32, :single}
    },
    scope_metrics: %{
      1 => {"scope", {:msg, :scope}, :single},
      2 => {"metrics", {:msg, :metric}, :repeated},
      3 => {"schemaUrl", :string, :single}
    },
    scope_logs: %{
      1 => {"scope", {:msg, :scope}, :single},
      2 => {"logRecords", {:msg, :log_record}, :repeated},
      3 => {"schemaUrl", :string, :single}
    },
    scope: %{
      1 => {"name", :string, :single},
      2 => {"version", :string, :single},
      3 => {"attributes", {:msg, :key_value}, :repeated},
      4 => {"droppedAttributesCount", :uint32, :single}
    },
    metric: %{
      1 => {"name", :string, :single},
      2 => {"description", :string, :single},
      3 => {"unit", :string, :single},
      5 => {"gauge", {:msg, :gauge}, :single},
      7 => {"sum", {:msg, :sum}, :single},
      9 => {"histogram", {:msg, :histogram}, :single},
      10 => {"exponentialHistogram", {:msg, :exponential_histogram}, :single},
      11 => {"summary", {:msg, :summary}, :single},
      12 => {"metadata", {:msg, :key_value}, :repeated}
    },
    gauge: %{1 => {"dataPoints", {:msg, :number_point}, :repeated}},
    sum: %{
      1 => {"dataPoints", {:msg, :number_point}, :repeated},
      2 => {"aggregationTemporality", :enum, :single},
      3 => {"isMonotonic", :bool, :single}
    },
    histogram: %{
      1 => {"dataPoints", {:msg, :histogram_point}, :repeated},
      2 => {"aggregationTemporality", :enum, :single}
    },
    exponential_histogram: %{
      1 => {"dataPoints", {:msg, :exponential_point}, :repeated},
      2 => {"aggregationTemporality", :enum, :single}
    },
    summary: %{1 => {"dataPoints", {:msg, :summary_point}, :repeated}},
    number_point: %{
      2 => {"startTimeUnixNano", :fixed64, :single},
      3 => {"timeUnixNano", :fixed64, :single},
      4 => {"asDouble", :double, :optional},
      5 => {"exemplars", {:msg, :exemplar}, :repeated},
      6 => {"asInt", :sfixed64, :optional},
      7 => {"attributes", {:msg, :key_value}, :repeated},
      8 => {"flags", :uint32, :single}
    },
    histogram_point: %{
      2 => {"startTimeUnixNano", :fixed64, :single},
      3 => {"timeUnixNano", :fixed64, :single},
      4 => {"count", :fixed64, :single},
      5 => {"sum", :double, :optional},
      6 => {"bucketCounts", :fixed64, :repeated},
      7 => {"explicitBounds", :double, :repeated},
      8 => {"exemplars", {:msg, :exemplar}, :repeated},
      9 => {"attributes", {:msg, :key_value}, :repeated},
      10 => {"flags", :uint32, :single},
      11 => {"min", :double, :optional},
      12 => {"max", :double, :optional}
    },
    exponential_point: %{
      1 => {"attributes", {:msg, :key_value}, :repeated},
      2 => {"startTimeUnixNano", :fixed64, :single},
      3 => {"timeUnixNano", :fixed64, :single},
      4 => {"count", :fixed64, :single},
      5 => {"sum", :double, :optional},
      6 => {"scale", :sint32, :single},
      7 => {"zeroCount", :fixed64, :single},
      8 => {"positive", {:msg, :buckets}, :single},
      9 => {"negative", {:msg, :buckets}, :single},
      10 => {"flags", :uint32, :single},
      11 => {"exemplars", {:msg, :exemplar}, :repeated},
      12 => {"min", :double, :optional},
      13 => {"max", :double, :optional},
      14 => {"zeroThreshold", :double, :single}
    },
    buckets: %{
      1 => {"offset", :sint32, :single},
      2 => {"bucketCounts", :uint64, :repeated}
    },
    summary_point: %{
      2 => {"startTimeUnixNano", :fixed64, :single},
      3 => {"timeUnixNano", :fixed64, :single},
      4 => {"count", :fixed64, :single},
      5 => {"sum", :double, :single},
      6 => {"quantileValues", {:msg, :quantile}, :repeated},
      7 => {"attributes", {:msg, :key_value}, :repeated},
      8 => {"flags", :uint32, :single}
    },
    quantile: %{1 => {"quantile", :double, :single}, 2 => {"value", :double, :single}},
    exemplar: %{
      2 => {"timeUnixNano", :fixed64, :single},
      3 => {"asDouble", :double, :optional},
      4 => {"spanId", :hex, :single},
      5 => {"traceId", :hex, :single},
      6 => {"asInt", :sfixed64, :optional},
      7 => {"filteredAttributes", {:msg, :key_value}, :repeated}
    },
    log_record: %{
      1 => {"timeUnixNano", :fixed64, :single},
      2 => {"severityNumber", :enum, :single},
      3 => {"severityText", :string, :single},
      5 => {"body", {:msg, :any_value}, :single},
      6 => {"attributes", {:msg, :key_value}, :repeated},
      7 => {"droppedAttributesCount", :uint32, :single},
      8 => {"flags", :fixed32, :single},
      9 => {"traceId", :hex, :single},
      10 => {"spanId", :hex, :single},
      11 => {"observedTimeUnixNano", :fixed64, :single},
      12 => {"eventName", :string, :single}
    },
    key_value: %{1 => {"key", :string, :single}, 2 => {"value", {:msg, :any_value}, :single}},
    any_value: %{
      1 => {"stringValue", :string, :optional},
      2 => {"boolValue", :bool, :optional},
      3 => {"intValue", :int64, :optional},
      4 => {"doubleValue", :double, :optional},
      5 => {"arrayValue", {:msg, :array_value}, :single},
      6 => {"kvlistValue", {:msg, :kvlist_value}, :single},
      7 => {"bytesValue", :base64, :optional}
    },
    array_value: %{1 => {"values", {:msg, :any_value}, :repeated}},
    kvlist_value: %{1 => {"values", {:msg, :key_value}, :repeated}}
  }

  @fields Map.new(@schema, fn {message, fields} ->
            {message, Map.new(Map.values(fields), fn {name, type, _} -> {name, type} end)}
          end)

  @doc "The export request message of a signal."
  def request("metrics"), do: :metrics_request
  def request("logs"), do: :logs_request

  @doc """
  The fields of a message in the OTLP/JSON shape, as a map from the field
  name to its type. `Geared.Ingest.scrub/2` keeps only these fields.
  """
  def fields(message), do: Map.fetch!(@fields, message)

  @doc "Decodes an ExportMetricsServiceRequest or ExportLogsServiceRequest."
  def decode(signal, binary) when signal in ["metrics", "logs"] do
    {:ok, decode_message(binary, request(signal))}
  rescue
    _ -> {:error, :invalid_protobuf}
  end

  # Repeated fields collect in reverse order while the message is read, so
  # each element is added in constant time. They are reversed at the end.
  defp decode_message(binary, message) do
    fields = @schema[message]

    binary
    |> decode_fields(fields, %{})
    |> Map.new(fn {name, value} ->
      {name, if(is_list(value), do: Enum.reverse(value), else: value)}
    end)
  end

  defp decode_fields(<<>>, _fields, acc), do: acc

  defp decode_fields(binary, fields, acc) do
    {key, rest} = varint(binary)
    {number, wire} = {key >>> 3, key &&& 7}
    {raw, rest} = read(wire, rest)

    acc =
      case fields[number] do
        nil ->
          acc

        {name, type, :repeated} ->
          Map.put(acc, name, Enum.reverse(values(type, wire, raw), Map.get(acc, name, [])))

        {name, type, :optional} ->
          Map.put(acc, name, value(type, wire, raw))

        {name, type, :single} ->
          put_unless_default(acc, name, type, value(type, wire, raw))
      end

    decode_fields(rest, fields, acc)
  end

  # Proto3 fields without explicit presence treat the default value of their
  # type as absent.
  defp put_unless_default(acc, name, type, v) do
    if v === default(type), do: acc, else: Map.put(acc, name, v)
  end

  defp default(type) when type in [:string, :hex, :base64], do: ""
  defp default(type) when type in [:uint64, :int64, :fixed64, :sfixed64], do: "0"
  defp default(:bool), do: false
  defp default(:double), do: 0.0
  defp default({:msg, _}), do: nil
  defp default(_integer), do: 0

  defp read(0, binary), do: varint(binary)
  defp read(1, <<raw::binary-size(8), rest::binary>>), do: {raw, rest}
  defp read(5, <<raw::binary-size(4), rest::binary>>), do: {raw, rest}

  defp read(2, binary) do
    {length, rest} = varint(binary)
    <<raw::binary-size(^length), rest::binary>> = rest
    {raw, rest}
  end

  # A length-delimited field of a scalar type is a packed repeated field.
  defp values({:msg, _} = type, wire, raw), do: [value(type, wire, raw)]

  defp values(type, wire, raw) when wire == 2 and type not in [:string, :hex, :base64],
    do: packed(type, raw)

  defp values(type, wire, raw), do: [value(type, wire, raw)]

  defp packed(_type, <<>>), do: []

  defp packed(type, raw) do
    wire = if type in [:fixed64, :sfixed64, :double], do: 1, else: 0
    {item, rest} = read(wire, raw)
    [value(type, wire, item) | packed(type, rest)]
  end

  defp value({:msg, message}, 2, raw), do: decode_message(raw, message)
  defp value(:string, 2, raw), do: raw
  defp value(:hex, 2, raw), do: Base.encode16(raw, case: :lower)
  defp value(:base64, 2, raw), do: Base.encode64(raw)
  defp value(:bool, 0, raw), do: raw != 0
  defp value(:enum, 0, raw), do: raw
  defp value(:uint32, 0, raw), do: raw
  defp value(:uint64, 0, raw), do: Integer.to_string(raw)
  defp value(:int64, 0, raw), do: raw |> signed64() |> Integer.to_string()
  defp value(:sint32, 0, raw), do: bxor(raw >>> 1, -(raw &&& 1))
  defp value(:fixed32, 5, <<v::little-unsigned-32>>), do: v
  defp value(:fixed64, 1, <<v::little-unsigned-64>>), do: Integer.to_string(v)
  defp value(:sfixed64, 1, <<v::little-signed-64>>), do: Integer.to_string(v)
  # The OTLP/JSON mapping writes NaN and the infinities as strings.
  defp value(:double, 1, <<v::little-float-64>>), do: v
  defp value(:double, 1, <<0x7FF0000000000000::little-64>>), do: "Infinity"
  defp value(:double, 1, <<0xFFF0000000000000::little-64>>), do: "-Infinity"
  defp value(:double, 1, _nan), do: "NaN"

  defp signed64(v) when v >= 1 <<< 63, do: v - (1 <<< 64)
  defp signed64(v), do: v

  defp varint(binary, shift \\ 0, acc \\ 0)

  defp varint(<<1::1, bits::7, rest::binary>>, shift, acc),
    do: varint(rest, shift + 7, acc ||| bits <<< shift)

  defp varint(<<0::1, bits::7, rest::binary>>, shift, acc), do: {acc ||| bits <<< shift, rest}
end
