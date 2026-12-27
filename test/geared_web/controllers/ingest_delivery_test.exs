defmodule GearedWeb.IngestDeliveryTest do
  use GearedWeb.ConnCase, async: false
  @moduletag :capture_log

  alias Geared.Activity.Event
  alias Geared.Ingest.{Buffer, Payload}
  alias Geared.Repo

  defp post_json(path, body) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-geared-agent", "claude_code")
    |> post(path, JSON.encode!(body))
  end

  test "a timeout asks for a retry even when the original write later succeeds" do
    start_supervised!({Buffer, enabled: true, flush_ms: 60_000})
    body = Geared.Fixtures.request_log("late-commit")
    conn = post_json("/v1/logs", body)
    assert response(conn, 503) == ""
    assert get_resp_header(conn, "retry-after") == ["2"]
    assert Repo.aggregate(Payload, :count) == 0

    assert :ok = Buffer.flush()
    assert Repo.aggregate(Payload, :count) == 1
    stop_supervised!(Buffer)
    assert json_response(post_json("/v1/logs", body), 200) == %{}
    assert Repo.aggregate(Payload, :count) == 2
    assert Repo.aggregate(Event, :count) == 1
  end

  test "neither direct nor buffered requests acknowledge failed writes" do
    logs = %{"resourceLogs" => [%{"schemaUrl" => "a\u0000b"}]}
    hook = %{"session_id" => String.duplicate("x", 300), "hook_event_name" => "Stop"}

    for enabled <- [false, true] do
      if enabled, do: start_supervised!({Buffer, enabled: true, batch_rows: 1})

      # The protobuf body has the same resourceLogs schemaUrl as the JSON body.
      protobuf =
        build_conn()
        |> put_req_header("content-type", "application/x-protobuf")
        |> post("/v1/logs", <<10, 5, 26, 3, "a", 0, "b">>)

      for conn <- [protobuf, post_json("/v1/logs", logs), post_json("/v1/hooks", hook)] do
        assert response(conn, 503) == ""
        assert get_resp_header(conn, "retry-after") == ["2"]
      end
    end

    assert Repo.aggregate(Payload, :count) == 0
    assert Repo.aggregate(Event, :count) == 0
  end
end
