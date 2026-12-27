defmodule GearedWeb.LoginLimitTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.Accounts
  alias GearedWeb.{FirstAdminController, LoginLimit}

  test "only verified proxy hops can identify the client" do
    peer = {10, 0, 0, 2}
    caddy = [{"x-forwarded-for", "192.0.2.1, 192.0.2.2"}]
    fly = [{"x-forwarded-for", "192.0.2.1, 192.0.2.2, 2001:db8::1"}]
    assert LoginLimit.client(peer, caddy, "") == peer
    assert LoginLimit.client(peer, caddy, "10.0.0.2") == {192, 0, 2, 2}
    assert LoginLimit.client(peer, fly, "10.0.0.2, 2001:db8::1") == {192, 0, 2, 2}
    assert LoginLimit.client(peer, caddy ++ fly, "10.0.0.2") == peer
    assert LoginLimit.client(peer, [{"x-forwarded-for", "192.0.2.1, bad"}], "10.0.0.2") == peer
  end

  test "the HTTP login page opens and a connected view without peer data still enforces the quota",
       %{conn: conn} do
    user = user_fixture()
    conn = conn |> Plug.Test.put_peer_data(%{}) |> get(~p"/users/log-in")
    assert html_response(conn, 200) =~ "login_form_magic"

    conn =
      put_private(conn, :live_view_connect_info, %{x_headers: [{"x-forwarded-for", "192.0.2.1"}]})

    for _ <- 1..30, do: assert(LoginLimit.allow?(:send, :unknown))
    {:ok, view, _} = live(conn)

    assert {:error, {:live_redirect, %{to: "/users/log-in"}}} =
             view |> form("#login_form_magic", user: %{email: user.email}) |> render_submit()

    refute Geared.Repo.get_by(Accounts.UserToken, user_id: user.id)
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(recycle(conn), "/")
  end

  test "the email quota spans addresses and ignores case", %{conn: conn} do
    user = user_fixture()

    for i <- 1..3 do
      assert LoginLimit.send_link?({192, 0, 2, i}, String.upcase(user.email))
    end

    {:ok, view, _} = live(conn, ~p"/users/log-in")

    {:ok, _, html} =
      view
      |> form("#login_form_magic", user: %{email: user.email})
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "If an admin invited this email"
    refute Geared.Repo.get_by(Accounts.UserToken, user_id: user.id)
  end

  test "both link formats share the preview quota and a blocked POST preserves the token", %{
    conn: conn
  } do
    {token, _} = generate_user_magic_link_token(user_fixture())
    ip = {192, 0, 2, 7}
    conn = Plug.Test.put_peer_data(%{conn | remote_ip: ip}, %{address: ip})
    for _ <- 1..30, do: assert(LoginLimit.allow?(:preview, ip))

    for path <- ["/users/log-in/#{token}", "/users/log-in/confirm?secret=#{token}"] do
      assert redirected_to(get(conn, path)) == "/users/log-in"
    end

    for i <- 1..29 do
      request = put_req_header(conn, "x-forwarded-for", "192.0.2.#{i}")
      assert post(request, "/users/log-in", user: %{token: "invalid"}).status == 302
    end

    assert post(conn, "/users/log-in", user: %{token: ["bad"]}).status == 400
    blocked = post(conn, "/users/log-in", user: %{token: token})
    assert blocked.status == 429
    assert get_resp_header(blocked, "retry-after") == ["60"]
    refute get_session(blocked, :user_token)
    assert Accounts.get_user_by_magic_link_token(token)
  end

  test "setup code checks share a quota across GET and POST", %{conn: conn} do
    conn = %{conn | remote_ip: {192, 0, 2, 8}}
    for _ <- 1..30, do: assert(get(conn, "/first-admin/wrong").status == 404)
    path = "/first-admin/setup?secret=#{FirstAdminController.code()}"
    assert post(conn, path, admin: %{email: "admin@example.org"}).status == 429
    refute Accounts.users?()
  end
end
