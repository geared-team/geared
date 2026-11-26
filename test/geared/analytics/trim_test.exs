defmodule Geared.Analytics.TrimTest do
  use Geared.DataCase, async: true

  alias Geared.{Analytics, Ingest}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp tool_results(tool, calls, failures) do
    records =
      for i <- 1..calls do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" => [
            attr("session.id", "s1"),
            attr("tool_name", tool),
            attr("tool_use_id", "#{tool}-#{i}"),
            attr("success", if(i <= failures, do: "false", else: "true"))
          ]
        }
      end

    Ingest.ingest("logs", %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]})
  end

  test "reports a tool that fails often, only with enough calls" do
    tool_results("WebFetch", 30, 6)
    tool_results("Read", 5, 3)

    filters = %{
      since: DateTime.add(DateTime.utc_now(), -3600),
      until: DateTime.utc_now(),
      teams: :all,
      agent: nil
    }

    ids = Analytics.findings(filters) |> Enum.map(& &1.id)

    assert "tool-WebFetch" in ids
    refute "tool-Read" in ids
  end
end
