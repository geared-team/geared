defmodule GearedWeb.OtlpControllerTest do
  use GearedWeb.ConnCase, async: true

  import Geared.Fixtures
  alias Geared.Repo
  alias Geared.Telemetry.{Event, MetricPoint, Payload}

  defp post_json(conn, path, body) do
    conn |> put_req_header("content-type", "application/json") |> post(path, Jason.encode!(body))
  end

  test "stores the raw payload and its derived rows", %{conn: conn} do
    assert conn |> post_json("/v1/metrics", otlp("claude_metrics")) |> json_response(200) == %{}
    assert conn |> post_json("/v1/logs", otlp("claude_logs")) |> json_response(200) == %{}

    assert Repo.aggregate(Payload, :count) == 2
    assert Repo.aggregate(MetricPoint, :count) == 8
    assert Repo.aggregate(Event, :count) == 12
  end

  @tag :capture_log
  test "keeps the raw payload when derivation fails", %{conn: conn} do
    body = %{
      "resourceLogs" => [
        %{"scopeLogs" => [%{"logRecords" => [%{"body" => %{"stringValue" => "x"}}]}]}
      ]
    }

    assert conn |> post_json("/v1/logs", body) |> json_response(200) == %{}
    assert Repo.aggregate(Payload, :count) == 1
    assert Repo.aggregate(Event, :count) == 0
  end

  test "rejects protobuf with a hint to switch protocols", %{conn: conn} do
    conn =
      conn |> put_req_header("content-type", "application/x-protobuf") |> post("/v1/metrics", "")

    assert json_response(conn, 415)["error"] =~ "http/json"
    assert Repo.aggregate(Payload, :count) == 0
  end
end
