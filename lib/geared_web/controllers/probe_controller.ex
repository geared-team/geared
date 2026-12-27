defmodule GearedWeb.ProbeController do
  use GearedWeb, :controller

  def live(conn, _params), do: text(conn, "ok")

  def ready(conn, _params) do
    if Geared.Operations.ready?() do
      text(conn, "ok")
    else
      conn |> put_status(:service_unavailable) |> text("not ready")
    end
  end
end
