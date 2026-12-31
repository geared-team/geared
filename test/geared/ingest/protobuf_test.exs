defmodule Geared.Ingest.ProtobufTest do
  use ExUnit.Case, async: true

  import Geared.Fixtures
  import Bitwise
  alias Geared.Ingest.Protobuf

  for {name, signal} <- [
        {"claude_logs", "logs"},
        {"claude_metrics", "metrics"},
        {"codex_logs", "logs"},
        {"codex_metrics", "metrics"}
      ] do
    test "decodes #{name} exactly like the official OpenTelemetry library" do
      assert Protobuf.decode(unquote(signal), protobuf(unquote(name))) ==
               {:ok, protobuf_reference(unquote(name))}
    end
  end

  test "keeps a zero value in a oneof and drops a default scalar" do
    # NumberDataPoint{as_double: 0.0 (field 4), flags: 0 (field 8)}
    point = <<0x21, 0::64, 0x40, 0>>
    gauge = field(1, point)
    metric = field(1, "m") <> field(5, gauge)
    request = field(1, field(2, field(2, metric)))

    assert {:ok, %{"resourceMetrics" => [rm]}} = Protobuf.decode("metrics", request)
    assert [%{"metrics" => [%{"gauge" => %{"dataPoints" => [point]}}]}] = rm["scopeMetrics"]
    assert point == %{"asDouble" => 0.0}
  end

  defp field(number, payload),
    do: <<number <<< 3 ||| 2>> <> varint(byte_size(payload)) <> payload

  defp varint(n) when n < 128, do: <<n>>
  defp varint(n), do: <<1::1, n &&& 127::7>> <> varint(n >>> 7)

  # `records` is a sequence of encoded ScopeLogs.log_records fields.
  defp logs_request(records), do: field(1, field(2, records))

  test "decodes deeply nested values and large batches in linear time" do
    # AnyValue{array_value: [empty, <nested>]} at each of 40 levels.
    nested =
      Enum.reduce(1..40, <<>>, fn _, inner ->
        field(5, field(1, <<>>) <> field(1, inner))
      end)

    record = field(5, nested)
    record_count = 50_000
    flat = :binary.copy(field(2, <<>>), record_count)

    {deep_us, {:ok, _}} =
      :timer.tc(fn -> Protobuf.decode("logs", logs_request(field(2, record))) end)

    {flat_us, {:ok, decoded}} = :timer.tc(fn -> Protobuf.decode("logs", logs_request(flat)) end)

    assert deep_us < 200_000
    assert flat_us < 2_000_000
    assert [%{"scopeLogs" => [%{"logRecords" => records}]}] = decoded["resourceLogs"]
    assert length(records) == record_count
  end

  test "keeps the string \"0\" and decodes infinity as a string" do
    kv = field(1, "0") <> field(2, <<0x21, 0x7FF0000000000000::little-64>>)
    record = field(6, kv)

    assert {:ok, %{"resourceLogs" => [rl]}} =
             Protobuf.decode("logs", logs_request(field(2, record)))

    assert [%{"logRecords" => [%{"attributes" => [attr]}]}] = rl["scopeLogs"]
    assert attr == %{"key" => "0", "value" => %{"doubleValue" => "Infinity"}}
  end

  test "rejects a truncated body" do
    assert Protobuf.decode("logs", <<0x0A, 0x05, 1>>) == {:error, :invalid_protobuf}
  end
end
