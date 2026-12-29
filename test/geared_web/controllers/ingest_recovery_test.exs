defmodule GearedWeb.IngestRecoveryTest do
  use GearedWeb.ConnCase, async: false
  @moduletag :capture_log

  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest.{Buffer, Payload}
  alias Geared.Repo
  import Geared.Fixtures

  test "a full buffer returns a retry delay and a replay stores each record once" do
    start_supervised!({Buffer, enabled: true, max_rows: 1, flush_ms: 60_000})
    item = Geared.Ingest.prepare("logs", request_log("first"), %{})
    request = :gen_server.send_request(Buffer, {:push, Map.put(item, :tenant, nil)})
    bodies = [{"/v1/logs", request_log("second")}, {"/v1/metrics", otlp("claude_metrics")}]

    for {path, body} <- bodies do
      conn = send_json(path, body)
      assert response(conn, 503) == ""
      assert get_resp_header(conn, "retry-after") == ["2"]
    end

    assert Repo.aggregate(Payload, :count) == 0
    assert :ok = Buffer.flush()
    assert {:reply, :ok} = :gen_server.wait_response(request, 1000)
    stop_supervised!(Buffer)

    for _ <- 1..2, {path, body} <- bodies do
      assert json_response(send_json(path, body), 200) == %{}
    end

    assert Repo.aggregate(Payload, :count) == 5
    assert Repo.aggregate(Event, :count) == 2
    assert Repo.aggregate(MetricPoint, :count) == 8
  end

  test "oversized compressed JSON and protobuf requests store nothing" do
    body = :zlib.gzip(:binary.copy(" ", 64_000_001))

    for path <- ["/v1/logs", "/v1/metrics"] do
      conn = build_conn() |> put_req_header("content-encoding", "gzip")
      protobuf = put_req_header(conn, "content-type", "application/x-protobuf")
      assert response(post(protobuf, path, body), 413) == ""

      assert_error_sent 413, fn ->
        conn |> put_req_header("content-type", "application/json") |> post(path, body)
      end
    end

    assert Repo.aggregate(Payload, :count) == 0
  end

  defp send_json(path, body) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> post(path, JSON.encode!(body))
  end
end
