defmodule GearedWeb.IntegrationController do
  use GearedWeb, :controller

  plug :require_workspace

  defp require_workspace(conn, _) do
    if get_session(conn, :demo), do: conn |> send_resp(:forbidden, "") |> halt(), else: conn
  end

  # A regular POST keeps the encoded credentials out of LiveView crash reports.
  def create(conn, %{"github_secret" => params}), do: save(conn, :github, params)
  def create(conn, %{"smtp_secret" => params}), do: save(conn, :smtp, params)

  defp save(conn, service, params) do
    path =
      if service == :smtp and conn.query_params["setup"] == "1",
        do: ~p"/settings/integrations?setup=1",
        else: ~p"/settings/integrations"

    case Geared.Integrations.save(conn.assigns.current_scope.user, service, params) do
      {:ok, action} ->
        conn |> put_flash(:info, action <> ".") |> redirect(to: path)

      {:error, :forbidden} ->
        send_resp(conn, 403, "")

      {:error, _} ->
        conn
        |> put_flash(:error, "Check the values and enter all required fields again.")
        |> redirect(to: path)
    end
  end
end
