defmodule GearedCloud.InvitationController do
  use GearedWeb, :controller
  import Phoenix.Component, only: [to_form: 2]
  import GearedWeb.LoginLimit, only: [limit_login: 2]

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

  def create(conn, %{"invitation" => %{"secret" => secret, "email" => email}}) do
    case GearedCloud.Invitation.accept(secret, email) do
      {:ok, _} -> render(conn, :accepted)
      _ -> invalid(conn)
    end
  end

  def create(conn, _), do: invalid(conn)

  defp invalid(conn), do: conn |> put_status(:unprocessable_entity) |> render(:invalid)
end
