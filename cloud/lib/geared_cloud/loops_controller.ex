defmodule GearedCloud.LoopsController do
  use GearedWeb, :controller

  def create(conn, _) do
    with secret when is_binary(secret) <- Application.get_env(:geared, :loops_webhook_secret),
         {:ok, body, conn} <- read_body(conn, length: 65_536),
         true <- signed?(conn, body, secret),
         {:ok, event} <- JSON.decode(body),
         :ok <- GearedCloud.Waitlist.receive_event(event) do
      send_resp(conn, 204, "")
    else
      nil -> send_resp(conn, 404, "")
      {:more, _, _} -> send_resp(conn, 413, "")
      false -> send_resp(conn, 401, "")
      _ -> send_resp(conn, 400, "")
    end
  end

  defp signed?(conn, body, secret) do
    with [id] <- get_req_header(conn, "webhook-id"),
         [timestamp] <- get_req_header(conn, "webhook-timestamp"),
         {seconds, ""} <- Integer.parse(timestamp),
         true <- abs(System.system_time(:second) - seconds) <= 300,
         [signatures] <- get_req_header(conn, "webhook-signature"),
         {:ok, key} when key != "" <- Base.decode64(String.replace_prefix(secret, "whsec_", "")) do
      digest = :crypto.mac(:hmac, :sha256, key, [id, ".", timestamp, ".", body])
      expected = "v1," <> Base.encode64(digest)
      Enum.any?(String.split(signatures), &Plug.Crypto.secure_compare(&1, expected))
    else
      _ -> false
    end
  end
end
