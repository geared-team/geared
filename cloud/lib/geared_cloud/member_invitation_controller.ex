defmodule GearedCloud.MemberInvitationController do
  use GearedWeb, :controller
  import Phoenix.Component, only: [to_form: 2]
  import GearedWeb.LoginLimit, only: [limit_login: 2]
  alias GearedCloud.{BrowserAuth, MemberInvitations}

  import GearedCloud.WorkOS, only: [require_local: 2]
  plug :require_local
  plug :limit_login, :redeem when action == :create

  def show(conn, %{"secret" => secret}) when is_binary(secret) do
    conn
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("cache-control", "no-store")
    |> render(:show, form: to_form(%{"secret" => secret}, as: :invitation))
  end

  def show(conn, _), do: invalid(conn)

  def create(conn, %{"invitation" => %{"secret" => secret, "email" => email}})
      when is_binary(email) do
    identity = BrowserAuth.identity(get_session(conn))

    with true <-
           is_nil(identity) or
             String.downcase(BrowserAuth.email(identity)) == String.downcase(String.trim(email)),
         {:ok, _} <- MemberInvitations.accept(secret, email) do
      conn
      |> put_flash(:info, "You joined the organization.")
      |> redirect(to: if(identity, do: ~p"/o", else: ~p"/cloud/login"))
    else
      _ -> invalid(conn)
    end
  end

  def create(conn, _), do: invalid(conn)

  defp invalid(conn),
    do:
      send_resp(
        conn,
        422,
        "Check the recipient address, the current login and the latest invitation link."
      )
end
