defmodule GearedWeb.IntegrationController do
  use GearedWeb, :controller

  plug :require_workspace

  defp require_workspace(conn, _) do
    workspace = to_string(Geared.Tenant.id() || :default)

    cond do
      get_session(conn, :demo) ->
        conn |> send_resp(:forbidden, "") |> halt()

      conn.body_params["workspace"] != workspace ->
        conn
        |> put_flash(
          :error,
          "The active organization changed. Check the organization and enter the settings again."
        )
        |> redirect(to: ~p"/settings/integrations")
        |> halt()

      true ->
        conn
    end
  end

  # A regular POST keeps the encoded credentials out of LiveView crash reports.
  def create(conn, _params), do: submit(conn, conn.body_params)

  defp submit(conn, %{"github_secret" => params}), do: save(conn, :github, params)
  defp submit(conn, %{"smtp_secret" => params}), do: save(conn, :smtp, params)

  defp submit(conn, %{"chatgpt_secret" => params}), do: save(conn, :chatgpt, params)
  defp submit(conn, %{"claude_secret" => params}), do: save(conn, :claude, params)

  defp submit(conn, _), do: send_resp(conn, 400, "")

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
