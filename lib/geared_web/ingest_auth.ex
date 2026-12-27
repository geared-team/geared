defmodule GearedWeb.IngestAuth do
  @moduledoc """
  Reads `Authorization: Bearer <token>` on the ingest endpoints and assigns
  `ingest_stamp`, the attributes that the token sets on every row.
  `Geared.Accounts.ingest_stamp/1` decides. A request that it refuses gets
  a 401.
  """

  import Plug.Conn

  def init_limits do
    :ets.new(__MODULE__, [:public, :named_table, write_concurrency: true])
  end

  def expire_limits do
    :ets.select_delete(__MODULE__, [{{{:"$1", :_}, :_}, [{:<, :"$1", minute()}], [true]}])
  end

  defp minute, do: Integer.floor_div(System.monotonic_time(:second), 60)

  def init(opts), do: opts

  def call(conn, opts) do
    conn = register_before_send(conn, &GearedWeb.MetricsController.count/1)
    token = bearer(conn)

    case Geared.Accounts.ingest_stamp(token) do
      {:ok, stamp} ->
        limit =
          Keyword.get_lazy(opts, :limit, fn ->
            Application.get_env(:geared, :ingest_requests_per_minute, 6000)
          end)

        now = System.monotonic_time(:second)
        client = if token, do: Geared.Accounts.IngestToken.hash(token), else: conn.remote_ip
        key = {Integer.floor_div(now, 60), client}

        if :ets.update_counter(__MODULE__, key, 1, {key, 0}) <= limit do
          assign(conn, :ingest_stamp, stamp)
        else
          wait = 60 - Integer.mod(now, 60)

          conn
          |> put_resp_header("retry-after", Integer.to_string(wait))
          |> send_resp(429, "")
          |> halt()
        end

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
