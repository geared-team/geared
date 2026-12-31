defmodule Geared.Ingest.OtlpTest do
  use ExUnit.Case, async: true

  import Geared.Fixtures
  alias Geared.Ingest.Otlp

  @session "00000000-0000-4000-8000-000000000001"

  test "flattens metric data points and merges resource attributes into them" do
    points = Otlp.metric_points(otlp("claude_metrics"))

    assert Enum.count(points) == 8
    cost = Enum.find(points, &(&1.name == "claude_code.cost.usage"))

    assert cost.value == 0.0069684199999999995
    assert cost.temporality == 1
    assert cost.session_id == @session
    assert cost.time == DateTime.from_unix!(1_795_611_915_000_000, :microsecond)
    assert cost.attributes["model"] == "claude-haiku-5-5"
    assert cost.attributes["service.name"] == "claude-code"

    tokens =
      for p <- points,
          p.name == "claude_code.token.usage",
          into: %{},
          do: {p.attributes["type"], p.value}

    assert tokens == %{
             "input" => 2,
             "output" => 494,
             "cacheRead" => 12062,
             "cacheCreation" => 33003
           }
  end

  test "flattens log records into named events and keeps attribute values as sent" do
    events = Otlp.events(otlp("claude_logs"))

    api = Enum.find(events, &(&1.name == "claude_code.api_request"))
    assert api.session_id == @session
    assert api.time == DateTime.from_unix!(1_795_611_907_000_000, :microsecond)
    assert api.attributes["input_tokens"] == 2
    assert api.attributes["cost_usd"] == 0.0069684199999999995

    bash =
      Enum.find(
        events,
        &(&1.name == "claude_code.tool_result" and &1.attributes["tool_name"] == "Bash")
      )

    assert bash.attributes["success"] == "false"
    assert bash.attributes["duration_ms"] == "595"

    settings = Enum.find(events, &(&1.name == "claude_code.managed_settings_resolved"))
    assert settings.attributes["managed_settings.sources"] == []
  end

  test "falls back to event.name and observed time when body and time are missing" do
    body = %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "0",
                  "observedTimeUnixNano" => 1_000_000_000,
                  "attributes" => [
                    %{"key" => "event.name", "value" => %{"stringValue" => "tool_result"}}
                  ]
                }
              ]
            }
          ]
        }
      ]
    }

    assert [%{name: "tool_result", time: ~U[1970-01-01 00:00:01.000000Z]}] = Otlp.events(body)
  end

  test "does not use a free-text log body as the event name" do
    record = %{
      "timeUnixNano" => "1",
      "body" => %{"stringValue" => String.duplicate("long log line ", 30)}
    }

    body = %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => [record]}]}]}

    assert [%{name: "log"}] = Otlp.events(body)
  end

  test "decodes every AnyValue shape" do
    assert Otlp.any_value(%{"intValue" => "42"}) == 42
    assert Otlp.any_value(%{"intValue" => 42}) == 42
    assert Otlp.any_value(%{"doubleValue" => 1.5}) == 1.5
    assert Otlp.any_value(%{"boolValue" => false}) == false
    assert Otlp.any_value(%{"arrayValue" => %{"values" => [%{"stringValue" => "a"}]}}) == ["a"]
    assert Otlp.any_value(%{"arrayValue" => %{}}) == []

    assert Otlp.any_value(%{
             "kvlistValue" => %{
               "values" => [%{"key" => "model", "value" => %{"intValue" => "1"}}]
             }
           }) ==
             %{"model" => 1}

    assert Otlp.any_value(%{}) == nil
  end
end
