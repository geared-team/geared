defmodule Geared.Ingest.CursorTest do
  use Geared.DataCase, async: true

  alias Geared.Ingest
  alias Geared.Activity.Event
  alias Geared.Ingest.Payload

  # The shape of the Cursor Enterprise export, from its wire reference. No
  # capture of a real export exists yet.
  defp str(key, value), do: %{"key" => key, "value" => %{"stringValue" => value}}
  defp int(key, value), do: %{"key" => key, "value" => %{"intValue" => to_string(value)}}

  defp api_request do
    %{
      "resourceLogs" => [
        %{
          "resource" => %{
            "attributes" => [
              str("service.name", "cursor"),
              int("cursor.team.id", 42),
              str("cursor.surface", "desktop"),
              int("cursor.user.id", 7),
              str("cursor.user.email", "dev@example.com")
            ]
          },
          "scopeLogs" => [
            %{
              "scope" => %{"name" => "cursor.telemetry", "version" => "0.1.0"},
              "logRecords" => [
                %{
                  "timeUnixNano" => "1795611950742000000",
                  "severityNumber" => 9,
                  "body" => %{"stringValue" => "api_request"},
                  "attributes" => [
                    str("cursor.event.id", "customer-telemetry:v1:abc"),
                    str("cursor.conversation.id", "composer-1"),
                    str("cursor.project.name", "secret project"),
                    str("cursor.model.name", "claude-opus-5-5"),
                    int("cursor.api.request.input_tokens", 120),
                    int("cursor.api.request.output_tokens", 40),
                    int("cursor.api.request.cache_read_tokens", 9000),
                    int("cursor.api.request.cache_creation_tokens", 300)
                  ]
                }
              ]
            }
          ]
        }
      ]
    }
  end

  test "an api_request is a request of its conversation and person, after a resend and a new derive" do
    Ingest.ingest("logs", api_request())
    Ingest.ingest("logs", api_request())

    assert [event] = Repo.all(Event)
    assert %{agent: "cursor", kind: "request", session_id: "composer-1"} = event
    assert event.source_key == "cursor:request:customer-telemetry:v1:abc"
    assert event.attributes["user.email"] == "dev@example.com"
    refute Map.has_key?(event.attributes, "cursor.project.name")

    assert Map.take(
             event.data,
             ~w(model input_tokens output_tokens cache_read_tokens cache_creation_tokens)
           ) ==
             %{
               "model" => "claude-opus-5-5",
               "input_tokens" => 120,
               "output_tokens" => 40,
               "cache_read_tokens" => 9000,
               "cache_creation_tokens" => 300
             }

    Repo.delete_all(Event)
    Payload |> Repo.all() |> Enum.each(&Ingest.derive/1)

    assert [again] = Repo.all(Event)
    assert again.session_id == "composer-1"
    assert again.attributes["user.email"] == "dev@example.com"
    assert again.data == event.data
  end
end
