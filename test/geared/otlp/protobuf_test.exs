defmodule Geared.Otlp.ProtobufTest do
  use ExUnit.Case, async: true

  import Geared.Fixtures
  alias Geared.Otlp.Protobuf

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
    gauge = <<0x0A, byte_size(point)>> <> point
    metric = <<0x0A, 1, "m", 0x2A, byte_size(gauge)>> <> gauge
    scope = <<0x12, byte_size(metric)>> <> metric
    resource = <<0x12, byte_size(scope)>> <> scope
    request = <<0x0A, byte_size(resource)>> <> resource

    assert {:ok, %{"resourceMetrics" => [rm]}} = Protobuf.decode("metrics", request)
    assert [%{"metrics" => [%{"gauge" => %{"dataPoints" => [point]}}]}] = rm["scopeMetrics"]
    assert point == %{"asDouble" => 0.0}
  end

  test "rejects a truncated body" do
    assert Protobuf.decode("logs", <<0x0A, 0x05, 1>>) == {:error, :invalid_protobuf}
  end
end
