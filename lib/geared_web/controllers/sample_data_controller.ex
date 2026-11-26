defmodule GearedWeb.SampleDataController do
  @moduledoc "Loads and removes the sample data (`Geared.SampleData`). Only an admin may."

  use GearedWeb, :controller

  alias Geared.SampleData

  plug :require_admin

  def create(conn, _params) do
    case SampleData.load() do
      :ok ->
        conn
        |> put_flash(:info, "Geared loaded the sample data. Remove it from the bar at the top.")
        |> redirect(to: ~p"/")

      {:error, :not_empty} ->
        conn
        |> put_flash(:error, "Geared loads sample data only when it has no data yet.")
        |> redirect(to: ~p"/setup")
    end
  end

  def delete(conn, _params) do
    :ok = SampleData.remove()

    conn
    |> put_flash(:info, "Geared removed the sample data. Your own data stays.")
    |> redirect(to: ~p"/")
  end

  defp require_admin(conn, _opts) do
    if conn.assigns.current_scope.role == "admin" do
      conn
    else
      conn
      |> put_flash(:error, "Only an admin can change the sample data.")
      |> redirect(to: ~p"/")
      |> halt()
    end
  end
end
