defmodule GearedWeb.OtlpController do
  @moduledoc "OTLP/HTTP receiver. Accepts the http/json protocol."

  use GearedWeb, :controller

  def metrics(conn, _params), do: ingest(conn, "metrics")
  def logs(conn, _params), do: ingest(conn, "logs")

  defp ingest(conn, signal) do
    case get_req_header(conn, "content-type") do
      ["application/json" <> _] ->
        Geared.Telemetry.ingest(signal, conn.body_params)
        json(conn, %{})

      _ ->
        conn
        |> put_status(:unsupported_media_type)
        |> json(%{
          error: "Geared accepts OTLP http/json. Set OTEL_EXPORTER_OTLP_PROTOCOL=http/json."
        })
    end
  end
end
