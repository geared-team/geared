defmodule GearedWeb.MetricsController do
  use GearedWeb, :controller
  alias Geared.Operations.{History, Local}

  def init_counters do
    :ets.new(__MODULE__, [:named_table, :public, write_concurrency: true])
  end

  def count(conn) do
    class = div(conn.status, 100)
    :ets.update_counter(__MODULE__, class, 1, {class, 0})
    conn
  end

  def show(conn, _) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case Application.get_env(:geared, :metrics_token) do
      token when is_binary(token) and byte_size(token) >= 32 ->
        with ["Bearer " <> supplied] <- get_req_header(conn, "authorization"),
             true <- Plug.Crypto.secure_compare(token, supplied) do
          conn
          |> put_resp_header("content-type", "text/plain; version=0.0.4; charset=utf-8")
          |> send_resp(200, render_metrics())
        else
          _ -> conn |> put_resp_header("www-authenticate", "Bearer") |> send_resp(401, "")
        end

      _ ->
        send_resp(conn, 404, "")
    end
  end

  defp render_metrics do
    disk = Local.disk(System.get_env("GEARED_DATA_DIR", "."))
    backup = Local.last_backup(System.get_env("GEARED_BACKUP_DIR", "/var/lib/geared/backups"))

    [
      "# HELP geared_ingest_requests_total Completed ingestion requests by HTTP status class since startup.\n# TYPE geared_ingest_requests_total counter\n",
      for(
        code <- [2, 4, 5],
        do:
          ~s(geared_ingest_requests_total{status="#{code}xx"} #{:ets.lookup_element(__MODULE__, code, 2, 0)}\n)
      ),
      gauge(
        "local_backup_timestamp_seconds",
        "Modification time of the newest local archive or zero if unavailable.",
        if(is_struct(backup, DateTime), do: DateTime.to_unix(backup), else: 0)
      ),
      if is_map(disk) do
        [
          gauge("disk_free_bytes", "Free space on the application disk.", disk.free_bytes),
          gauge("disk_total_bytes", "Total space on the application disk.", disk.total_bytes)
        ]
      else
        []
      end,
      database_metrics(disk)
    ]
  end

  defp database_metrics(disk) do
    if Geared.Operations.ready?() do
      [
        gauge("ready", "Whether the application can serve requests.", 1),
        gauge(
          "disk_days_left",
          "Estimated days before the application disk fills.",
          History.days_left(disk)
        ),
        "# HELP geared_maintenance_failed Whether the latest recorded task failed.\n# TYPE geared_maintenance_failed gauge\n",
        for(
          {job, outcome} <- History.latest(),
          job in ~w(retention github notifications email backfill),
          do:
            ~s(geared_maintenance_failed{task="#{job}"} #{if outcome == "failed", do: 1, else: 0}\n)
        )
      ]
    else
      gauge("ready", "Whether the application can serve requests.", 0)
    end
  end

  defp gauge(_, _, nil), do: []

  defp gauge(name, help, value),
    do: "# HELP geared_#{name} #{help}\n# TYPE geared_#{name} gauge\ngeared_#{name} #{value}\n"
end
