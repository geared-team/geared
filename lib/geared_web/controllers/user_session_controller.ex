defmodule GearedWeb.UserSessionController do
  use GearedWeb, :controller

  alias Geared.Accounts
  alias GearedWeb.UserAuth

  import GearedWeb.LoginLimit, only: [limit_login: 2]

  plug :limit_login, :redeem when action == :create

  def create(conn, %{"user" => %{"token" => token} = user_params}) when is_binary(token) do
    case Accounts.login_user_by_magic_link(token) do
      {:ok, {user, tokens_to_disconnect}} ->
        UserAuth.disconnect_sessions(tokens_to_disconnect)

        conn
        |> put_flash(:info, "Welcome!")
        |> UserAuth.log_in_user(user, user_params)

      _ ->
        conn
        |> put_flash(:error, "The link is invalid or it has expired.")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  def create(conn, _params), do: send_resp(conn, 400, "")

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> UserAuth.log_out_user()
  end
end
