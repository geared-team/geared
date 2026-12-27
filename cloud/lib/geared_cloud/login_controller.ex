defmodule GearedCloud.LoginController do
  use GearedWeb, :controller
  import Phoenix.Component, only: [to_form: 2]
  alias GearedCloud.{Login, WorkOS, InvitationDelivery}
  alias GearedWeb.LoginLimit
  import GearedWeb.LoginLimit, only: [limit_login: 2]
  plug :limit_login, :redeem when action == :redeem

  plug :limit_login, :workos when action in [:workos, :callback, :invitation]
  plug :private_response
  import GearedCloud.WorkOS, only: [require_local: 2]
  plug :require_local when action in [:create, :redeem]

  defp private_response(conn, _) do
    conn
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("cache-control", "no-store")
  end

  def show(conn, params) do
    conn
    |> assign(:workos, WorkOS.configured?())
    |> render(:show, form: to_form(Map.take(params, ["secret"]), as: :login))
  end

  def invitation(conn, %{"invitation_token" => token})
      when is_binary(token) and byte_size(token) in 1..1024 do
    with true <- WorkOS.configured?(),
         {:ok, email, invitation} <- InvitationDelivery.lookup(token) do
      {url, grant} = WorkOS.authorize(invitation_token: token, login_hint: email)

      conn
      |> put_session(:workos_invitation, invitation)
      |> put_session(:workos_grant, grant)
      |> redirect(external: url)
    else
      _ -> invalid_invitation(conn)
    end
  end

  def invitation(conn, _), do: invalid_invitation(conn)

  defp invalid_invitation(conn),
    do:
      conn
      |> put_flash(:error, "Use your latest invitation or ask for a new one.")
      |> redirect(to: ~p"/cloud/login")

  def workos(conn, _) do
    if WorkOS.configured?() do
      {url, grant} = WorkOS.authorize()

      conn
      |> delete_session(:workos_invitation)
      |> put_session(:workos_grant, grant)
      |> redirect(external: url)
    else
      send_resp(conn, 404, "")
    end
  end

  def callback(conn, params) do
    invitation = get_session(conn, :workos_invitation)
    callback_state = params["state"]
    grant = get_session(conn, :workos_grant)

    conn =
      case grant do
        {state, _, _} when state == callback_state ->
          conn |> delete_session(:workos_grant) |> delete_session(:workos_invitation)

        _ ->
          conn
      end

    with {:ok, email, sid} <- WorkOS.authenticate(grant, params),
         {:ok, target} <- accept(invitation, email),
         {:ok, session} <- Login.verified_session(email) do
      conn
      |> GearedWeb.UserAuth.login_cloud(session)
      |> put_session(:workos_sid, sid)
      |> open_target(
        if(is_nil(invitation) && get_session(conn, :device_login), do: :device, else: target),
        email
      )
    else
      _ ->
        conn
        |> put_flash(
          :error,
          "Login failed. Use the email address from your invitation."
        )
        |> redirect(to: ~p"/cloud/login")
    end
  end

  defp accept(nil, _), do: {:ok, nil}
  defp accept({context, hash}, email), do: context.accept_hash(hash, email)

  defp open_target(conn, :device, _), do: redirect(conn, to: ~p"/cloud/device")

  defp open_target(conn, target, email) do
    identity = %Login{email: email}
    orgs = GearedCloud.Organizations.list(identity)

    case destination(orgs, target) do
      nil -> redirect(conn, to: ~p"/o")
      org -> GearedCloud.BrowserAuth.open(conn, identity, org)
    end
  end

  defp destination([org], nil), do: org
  defp destination(_, nil), do: nil
  defp destination(orgs, target), do: Enum.find(orgs, &(&1.id == target or &1.slug == target))

  def create(conn, %{"login" => %{"email" => email}}) when is_binary(email) do
    if LoginLimit.send_link?(LoginLimit.client(conn.remote_ip, conn.req_headers), email),
      do: Login.send_link(email)

    conn
    |> put_flash(
      :info,
      "If this address has a Cloud membership, check your inbox for a login link."
    )
    |> redirect(to: ~p"/cloud/login")
  end

  def create(conn, _), do: send_resp(conn, 400, "")

  def redeem(conn, %{"login" => %{"secret" => secret}}) when is_binary(secret) do
    case Login.redeem(secret) do
      {:ok, session} ->
        conn
        |> GearedWeb.UserAuth.login_cloud(session)
        |> redirect(to: if(get_session(conn, :device_login), do: ~p"/cloud/device", else: ~p"/o"))

      _ ->
        conn
        |> put_flash(:error, "The link expired or is invalid.")
        |> redirect(to: ~p"/cloud/login")
    end
  end

  def redeem(conn, _), do: send_resp(conn, 400, "")

  def delete(conn, _), do: GearedWeb.UserAuth.log_out_user(conn)
end
