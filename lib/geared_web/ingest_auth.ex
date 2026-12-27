defmodule GearedWeb.IngestAuth do
  @moduledoc """
  Reads `Authorization: Bearer <token>` on the ingest endpoints and assigns
  `ingest_stamp`, the attributes that the token sets on every row.
  `Geared.Accounts.authenticate_ingest/1` decides. A request that it refuses gets
  a 401. Requests above the token or organization limit get a 429.
  """

  import Plug.Conn

  def init_limits do
    :ets.new(__MODULE__, [:public, :named_table, write_concurrency: true])
  end

  def expire_limits do
    current = minute()

    :ets.select_delete(__MODULE__, [
      {{{:"$1", {:organization_rejected, :_}}, :_}, [], [{:<, :"$1", current - 1}]},
      {{{:"$1", :_}, :_}, [], [{:<, :"$1", current}]}
    ])
  end

  defp minute, do: Integer.floor_div(System.monotonic_time(:second), 60)

  def init(opts), do: opts

  def call(conn, opts) do
    conn = register_before_send(conn, &GearedWeb.MetricsController.count/1)
    token = bearer(conn)

    case Geared.Accounts.authenticate_ingest(token) do
      {:ok, id, stamp} ->
        limit =
          Keyword.get_lazy(opts, :limit, fn ->
            Application.get_env(:geared, :ingest_requests_per_minute, 6000)
          end)

        now = System.monotonic_time(:second)
        client = if token, do: Geared.Accounts.IngestToken.hash(token), else: conn.remote_ip
        minute = Integer.floor_div(now, 60)

        if allowed?({minute, client}, limit) and organization_allowed?(minute, id) do
          conn
          |> assign(:ingest_token_hash, if(token, do: client))
          |> assign(:ingest_stamp, stamp)
          |> assign(:ingest_tenant, id)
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

  defp allowed?(key, limit), do: :ets.update_counter(__MODULE__, key, 1, {key, 0}) <= limit

  defp organization_allowed?(_minute, nil), do: true

  if Application.compile_env(:geared, :cloud) do
    defp organization_allowed?(minute, id) do
      if allowed?({minute, {:organization, id}}, GearedCloud.IngestQuota.limit!(id)) do
        true
      else
        key = {minute(), {:organization_rejected, id}}
        :ets.update_counter(__MODULE__, key, 1, {key, 0})
        false
      end
    end

    def organization_usage(id) do
      minute = minute()

      rejected =
        for window <- [minute - 1, minute], reduce: 0 do
          total ->
            total + :ets.lookup_element(__MODULE__, {window, {:organization_rejected, id}}, 2, 0)
        end

      requests = :ets.lookup_element(__MODULE__, {minute, {:organization, id}}, 2, 0)
      %{requests: requests, rejected: rejected}
    end
  end

  defp bearer(conn) do
    case get_req_header(conn, "authorization") do
      [] -> nil
      [value] -> parse_bearer(value)
      _ -> :error
    end
  end

  defp parse_bearer(value) do
    case String.split(value, " ", parts: 2, trim: true) do
      [scheme, token] ->
        if String.downcase(scheme) == "bearer", do: String.trim(token), else: :error

      _ ->
        :error
    end
  end
end
