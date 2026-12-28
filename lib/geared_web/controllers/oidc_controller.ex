defmodule GearedWeb.OIDCController do
  use GearedWeb, :controller

  alias Geared.OIDC
  alias GearedWeb.UserAuth
  import GearedWeb.LoginLimit, only: [limit_login: 2]

  plug :limit_login, :oidc_start when action == :start
  plug :limit_login, :oidc_callback when action == :callback

  def start(conn, _) do
    with %{} = config <- OIDC.config(),
         {:ok, context} <- OIDC.context(config),
         {:ok, url, flow} <-
           OIDC.authorize(context, Geared.Instance.base_url() <> "/users/oidc/callback") do
      conn
      |> put_session(:oidc, Phoenix.Token.encrypt(conn, "oidc", flow))
      |> redirect(external: url)
    else
      nil -> send_resp(conn, 404, "")
      _ -> failed(conn)
    end
  end

  def callback(conn, params) do
    token = get_session(conn, :oidc)
    conn = conn |> delete_session(:oidc) |> put_resp_header("referrer-policy", "no-referrer")

    with %{} = config <- OIDC.config(),
         {:ok, flow} <- Phoenix.Token.decrypt(conn, "oidc", token, max_age: 300),
         {:ok, user} <- OIDC.authenticate(config, flow, params) do
      UserAuth.log_in_user(conn, user)
    else
      nil -> send_resp(conn, 404, "")
      _ -> failed(conn)
    end
  end

  defp failed(conn) do
    conn
    |> delete_session(:oidc)
    |> put_flash(:error, "Sign-in failed. Try again or use a magic link.")
    |> redirect(to: ~p"/users/log-in")
  end
end
