defmodule GearedCloud.DeviceController do
  use GearedWeb, :controller
  import Phoenix.Component, only: [to_form: 2]
  import GearedWeb.LoginLimit, only: [limit_login: 2]
  alias GearedCloud.{BrowserAuth, DeviceGrant}

  plug :private_response
  plug :require_json when action in [:start, :token]
  plug :limit_login, :device_start when action == :start
  plug :limit_login, :device_approval when action == :approve
  plug :require_identity when action in [:show, :approve]

  defp private_response(conn, _) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  defp require_json(conn, _) do
    case get_req_header(conn, "content-type") do
      ["application/json" <> _] -> conn
      _ -> conn |> send_resp(415, "") |> halt()
    end
  end

  defp require_identity(conn, _) do
    case BrowserAuth.identity(get_session(conn)) do
      nil -> conn |> put_session(:device_login, true) |> redirect(to: ~p"/cloud/login") |> halt()
      identity -> assign(conn, :identity, identity)
    end
  end

  def start(conn, _), do: json(conn, DeviceGrant.start())

  def token(conn, _) do
    case DeviceGrant.redeem(conn.body_params["device_code"]) do
      :pending -> conn |> put_status(202) |> json(%{status: "pending"})
      {:ok, token} -> json(conn, %{token: token})
      _ -> conn |> put_status(410) |> json(%{status: "expired"})
    end
  end

  def show(conn, _) do
    options = for org <- DeviceGrant.options(conn.assigns.identity), do: {org.name, org.slug}
    render(conn, :show, options: options, form: to_form(%{}, as: :device))
  end

  def approve(conn, _) do
    with %{"device" => %{"slug" => slug, "code" => code}} <- conn.body_params,
         {:ok, name} <- DeviceGrant.approve(conn.assigns.identity, slug, code) do
      render(conn, :approved, name: name)
    else
      _ ->
        conn
        |> put_flash(
          :error,
          "Check your code and organization. Codes expire after 10 minutes. An admin must create the first token."
        )
        |> redirect(to: ~p"/cloud/device")
    end
  end
end
