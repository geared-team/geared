defmodule GearedWeb.IntegrationController do
  use GearedWeb, :controller

  # A regular POST keeps the encoded credentials out of LiveView crash reports.
  def create(conn, %{"github_secret" => params}), do: save(conn, :github, params)
  def create(conn, %{"smtp_secret" => params}), do: save(conn, :smtp, params)

  defp save(conn, service, params) do
    case Geared.Integrations.save(conn.assigns.current_scope.user, service, params) do
      {:ok, action} ->
        conn |> put_flash(:info, action <> ".") |> redirect(to: ~p"/settings/integrations")

      {:error, :forbidden} ->
        send_resp(conn, 403, "")

      {:error, _} ->
        conn
        |> put_flash(:error, "Check the values and enter all required fields again.")
        |> redirect(to: ~p"/settings/integrations")
    end
  end
end
