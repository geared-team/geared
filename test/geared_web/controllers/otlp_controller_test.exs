defmodule GearedWeb.OtlpControllerTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Ecto.Query
  import Geared.Fixtures
  alias Geared.Repo
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest.Payload

  defp post_json(conn, path, body) do
    conn |> put_req_header("content-type", "application/json") |> post(path, JSON.encode!(body))
  end

  defp post_protobuf(conn, path, body) do
    conn |> put_req_header("content-type", "application/x-protobuf") |> post(path, body)
  end

  # The rows are a set. Some rows differ only in their value, because the
  # allowlist drops the attribute that tells them apart, so the sort uses
  # the whole row.
  defp rows(schema) do
    schema
    |> Repo.all()
    |> Enum.map(&Map.drop(&1, [:__meta__, :id, :payload_id]))
    |> Enum.sort()
  end

  test "stores the raw payload and its derived rows", %{conn: conn} do
    assert conn |> post_json("/v1/metrics", otlp("claude_metrics")) |> json_response(200) == %{}
    assert conn |> post_json("/v1/logs", otlp("claude_logs")) |> json_response(200) == %{}

    assert Repo.aggregate(Payload, :count) == 2
    assert Repo.aggregate(MetricPoint, :count) == 8
    assert Repo.aggregate(Event, :count) == 12
  end

  test "stores the same rows from protobuf as from JSON", %{conn: conn} do
    post_json(conn, "/v1/logs", otlp("codex_logs"))
    post_json(conn, "/v1/metrics", otlp("codex_metrics"))
    from_json = {rows(Event), rows(MetricPoint)}
    Repo.delete_all(Payload)

    conn = post_protobuf(conn, "/v1/logs", protobuf("codex_logs"))
    assert response(conn, 200) == ""
    assert get_resp_header(conn, "content-type") == ["application/x-protobuf"]
    post_protobuf(build_conn(), "/v1/metrics", protobuf("codex_metrics"))

    assert {rows(Event), rows(MetricPoint)} == from_json
  end

  test "inflates a gzip body", %{conn: conn} do
    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("content-encoding", "gzip")
    |> post("/v1/logs", :zlib.gzip(JSON.encode!(otlp("claude_logs"))))
    |> json_response(200)

    assert Repo.aggregate(Event, :count) == 12
  end

  test "stores only the attributes on the allowlist", %{conn: conn} do
    post_json(conn, "/v1/logs", otlp("codex_logs"))

    stored = Repo.one!(Payload).body |> JSON.encode!()
    refute stored =~ ~s("arguments")
    refute stored =~ ~s("output")
    refute stored =~ "redacted-output"

    results = Repo.all(from e in Event, where: e.kind == "tool_result")
    assert Enum.all?(results, &(not Map.has_key?(&1.attributes, "arguments")))
    assert "git status" in Enum.map(results, & &1.data["command"])
  end

  test "answers 400 to a body that is not protobuf", %{conn: conn} do
    assert conn |> post_protobuf("/v1/logs", <<0x0A, 0x05, 1>>) |> response(400)
    assert Repo.aggregate(Payload, :count) == 0
  end

  test "answers 415 to other content types", %{conn: conn} do
    conn = conn |> put_req_header("content-type", "text/plain") |> post("/v1/logs", "x")
    assert json_response(conn, 415)["error"] =~ "protobuf"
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
end
