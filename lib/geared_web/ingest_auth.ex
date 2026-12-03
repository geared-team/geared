defmodule GearedWeb.IngestAuth do
  @moduledoc """
  Reads `Authorization: Bearer <token>` on the ingest endpoints and assigns
  `ingest_stamp`, the attributes that the token sets on every row.
  `Geared.Accounts.ingest_stamp/1` decides. A request that it refuses gets
  a 401.
  """

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    case Geared.Accounts.ingest_stamp(bearer(conn)) do
      {:ok, stamp} ->
        assign(conn, :ingest_stamp, stamp)

      :error ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(
          401,
          ~s({"error":"Send a valid ingest token in Authorization: Bearer <token>."})
        )
        |> halt()
    end
  end

  defp bearer(conn) do
    with [value] <- get_req_header(conn, "authorization"),
         [scheme, token] <- String.split(value, " ", parts: 2, trim: true),
         "bearer" <- String.downcase(scheme) do
      String.trim(token)
    else
      _ -> nil
    end
  end
end
