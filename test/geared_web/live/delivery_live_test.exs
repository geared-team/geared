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

  test "a direct push in a repository without deployments shows the merge rule", %{conn: conn} do
    Geared.Ingest.hook(
      %{
        "session_id" => "s1",
        "tool_use_id" => "t1",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main a07bb86] x"}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-repo" => "git@github.com:acme/api.git"}
    )

    Geared.Repo.insert!(%Geared.Outcomes.DirectDelivery{
      repo: "acme/api",
      sha: "a07bb86e93222e276ea5f7b40607a5ed925b2f96",
      session_id: "s1",
      committed_at: DateTime.utc_now(:second),
      synced_at: DateTime.utc_now(:second)
    })

    {:ok, view, _html} = live(conn, ~p"/delivery")

    assert has_element?(view, "#production-acme-api", "no deployments")
    assert has_element?(view, "#production-acme-api", "failed checks")
  end
end
