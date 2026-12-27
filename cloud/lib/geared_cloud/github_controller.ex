defmodule GearedCloud.GitHubController do
  use GearedWeb, :controller
  alias Geared.Tenant
  alias GearedCloud.{GitHubApp, GitHubInstallations}

  plug :require_organization_admin

  defp require_organization_admin(conn, _) do
    conn =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")

    if Tenant.id() && match?(%{user: %{role: "admin"}}, conn.assigns.current_scope),
      do: conn,
      else: conn |> send_resp(403, "") |> halt()
  end

  def start(conn, _) do
    if GitHubApp.configured?() && is_nil(GitHubInstallations.current()) do
      state = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      grant =
        {Tenant.id(), conn.assigns.current_scope.user.id, state,
         System.system_time(:second) + 600}

      conn
      |> put_session(:github_install, grant)
      |> redirect(external: GitHubApp.install_url(state))
    else
      failed(conn)
    end
  end

  def callback(conn, params) do
    grant = get_session(conn, :github_install)
    conn = delete_session(conn, :github_install)
    org = Tenant.id()
    user = conn.assigns.current_scope.user.id

    with {^org, ^user, expected, expires} <- grant,
         true <- System.system_time(:second) < expires,
         %{"state" => state, "code" => code, "installation_id" => raw}
         when is_binary(state) and is_binary(code) and code != "" and is_binary(raw) <- params,
         true <- Plug.Crypto.secure_compare(expected, state),
         {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 <- Integer.parse(raw),
         true <- GitHubApp.configured?(),
         {:ok, account} <- GitHubApp.verify_installation(code, id),
         :ok <- GitHubInstallations.connect(conn.assigns.current_scope, id, account) do
      conn |> put_flash(:info, "GitHub connected.") |> redirect(to: ~p"/settings/integrations")
    else
      _ -> failed(conn)
    end
  end

  def disconnect(conn, _) do
    conn = delete_session(conn, :github_install)

    case GitHubInstallations.disconnect(conn.assigns.current_scope) do
      :ok ->
        conn
        |> put_flash(:info, "GitHub disconnected.")
        |> redirect(to: ~p"/settings/integrations")

      _ ->
        failed(conn)
    end
  end

  defp failed(conn) do
    conn
    |> put_flash(
      :error,
      "Geared could not update the GitHub connection. Check the installation and try again."
    )
    |> redirect(to: ~p"/settings/integrations")
  end
end
