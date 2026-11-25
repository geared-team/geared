defmodule GearedWeb.DeliveryLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "warns when a session reports a commit but sent no hook call", %{conn: conn} do
    Geared.Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => "claude_code.commit.count",
                  "sum" => %{
                    "aggregationTemporality" => 1,
                    "dataPoints" => [
                      %{
                        "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                        "asInt" => "1",
                        "attributes" => [
                          %{"key" => "session.id", "value" => %{"stringValue" => "s1"}}
                        ]
                      }
                    ]
                  }
                }
              ]
            }
          ]
        }
      ]
    })

    {:ok, view, _html} = live(conn, ~p"/delivery")

    assert has_element?(view, "#coverage-warning", "1 of 1")
    assert has_element?(view, "#coverage", "0.0%")
  end
end
