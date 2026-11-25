defmodule GearedWeb.OtlpController do
  @moduledoc "OTLP/HTTP receiver. Accepts the http/protobuf and http/json protocols."

  use GearedWeb, :controller

  alias Geared.Otlp.Protobuf

  def metrics(conn, _params), do: ingest(conn, "metrics")
  def logs(conn, _params), do: ingest(conn, "logs")

  defp ingest(conn, signal) do
    case get_req_header(conn, "content-type") do
      ["application/json" <> _] ->
        Geared.Telemetry.ingest(signal, conn.body_params)
        json(conn, %{})

      [type] when type in ["application/x-protobuf", "application/protobuf"] ->
        ingest_protobuf(conn, signal)

      _ ->
        conn
        |> put_status(:unsupported_media_type)
        |> json(%{error: "Geared accepts OTLP over HTTP with protobuf or JSON."})
    end
  end

  # An empty ExportMetricsServiceResponse or ExportLogsServiceResponse is an
  # empty protobuf message.
  defp ingest_protobuf(conn, signal) do
    with {:ok, body, conn} <- GearedWeb.BodyReader.read_body(conn),
         {:ok, decoded} <- Protobuf.decode(signal, body) do
      Geared.Telemetry.ingest(signal, decoded)

      conn
      |> put_resp_content_type("application/x-protobuf", nil)
      |> send_resp(200, "")
    else
      {:more, _partial, conn} -> send_resp(conn, 413, "")
      _ -> send_resp(conn, 400, "")
    end
  end
end
