defmodule GearedWeb.OtlpController do
  @moduledoc "OTLP/HTTP receiver. Accepts the http/protobuf and http/json protocols."

  use GearedWeb, :controller

  alias Geared.Ingest
  alias Geared.Ingest.Protobuf

  def metrics(conn, _params), do: ingest(conn, "metrics")
  def logs(conn, _params), do: ingest(conn, "logs")

  defp ingest(conn, signal) do
    case get_req_header(conn, "content-type") do
      ["application/json" <> _] ->
        case Ingest.accept(signal, conn.body_params, conn.assigns.ingest_stamp) do
          :ok -> json(conn, %{})
          {:error, :full} -> busy(conn)
        end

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
    with {:ok, binary, conn} <- GearedWeb.BodyReader.read_body(conn),
         {:ok, body} <- Protobuf.decode(signal, binary),
         :ok <- Ingest.accept(signal, body, conn.assigns.ingest_stamp) do
      conn
      |> put_resp_content_type("application/x-protobuf", nil)
      |> send_resp(200, "")
    else
      {:more, _partial, conn} -> send_resp(conn, 413, "")
      {:error, :full} -> busy(conn)
      _ -> send_resp(conn, 400, "")
    end
  end

  # The buffer is full: the OTLP exporters send the data again after
  # `Retry-After` seconds.
  defp busy(conn) do
    conn
    |> put_resp_header("retry-after", "2")
    |> send_resp(503, "")
  end
end
