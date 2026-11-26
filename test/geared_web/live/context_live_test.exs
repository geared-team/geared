defmodule GearedWeb.ContextLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  setup do
    records =
      for i <- 1..5 do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr("session.id", "m#{i}"),
            attr("user.email", "ana@acme.dev"),
            attr("request_id", "m#{i}"),
            attr("model", "claude-opus-5-5"),
            attr("output_tokens", "15000"),
            attr("cache_read_tokens", "1000000")
          ]
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]
    })

    :ok
  end

  test "a trim finding links to the savings of the same person and period", %{conn: conn} do
    {:ok, person, _html} = live(conn, ~p"/people/ana@acme.dev")

    link = "/context?range=14d&person=ana%40acme.dev#savings-model"
    assert has_element?(person, ~s(#finding-savings-model-savings[href="#{link}"]), "$1.25")

    {:ok, context, _html} = live(conn, link)
    assert has_element?(context, "#savings-model", "$1.25")
    assert has_element?(context, ~s(#savings-model a[href="/sessions/m1"]))
    assert has_element?(context, "#savings-combined", "$1.25")
  end
end
