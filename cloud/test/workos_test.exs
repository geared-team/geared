defmodule GearedCloud.WorkOSTest do
  use GearedWeb.ConnCase, async: false
  import Geared.AccountsFixtures
  alias GearedCloud.{Login, Organizations, WorkOS}

  setup %{conn: conn} do
    previous = Application.get_env(:geared, :workos_client_id)
    old_key = Application.get_env(:geared, :workos_api_key)
    Application.put_env(:geared, :workos_api_key, "fake")
    opts = Req.default_options()
    Application.put_env(:geared, :workos_client_id, "client_test")
    Req.default_options(plug: {Req.Test, WorkOS})

    on_exit(fn ->
      Application.put_env(:geared, :workos_client_id, previous)
      Application.put_env(:geared, :workos_api_key, old_key)
      Req.default_options(opts)
    end)

    user = user_fixture()
    {:ok, request} = GearedCloud.request(%{email: user.email, organization: "Demo"}, user)
    :ok = GearedCloud.decide(request.id, "approved", user)
    {:ok, slug} = Organizations.reserve(request)
    start = post(conn, ~p"/cloud/workos")
    uri = URI.parse(redirected_to(start))
    assert uri.host == "api.workos.com"
    query = URI.decode_query(uri.query)
    assert query["provider"] == "authkit"
    assert query["redirect_uri"] == GearedWeb.Endpoint.url() <> "/cloud/workos/callback"

    %{
      user: user,
      slug: slug,
      start: start,
      query: query,
      params: %{state: query["state"], code: "test"}
    }
  end

  defp send_invite(email) do
    Req.Test.stub(WorkOS, fn conn ->
      assert conn.request_path == "/user_management/invitations"
      assert ["Bearer fake"] == get_req_header(conn, "authorization")
      {:ok, body, conn} = read_body(conn)
      assert %{"email" => ^email, "expires_in_days" => 2} = JSON.decode!(body)
      Req.Test.json(conn, %{email: email, token: "test-token"})
    end)
  end

  defp follow_invitation(conn, email) do
    start = get(conn, ~p"/cloud/workos/invitation?invitation_token=test-token")
    query = URI.decode_query(URI.parse(redirected_to(start)).query)
    assert query["login_hint"] == email
    assert query["invitation_token"] == "test-token"
    refute_received {:email, %{to: [{"", ^email}]}}
    {start, %{state: query["state"], code: "test"}}
  end

  test "only the verified recipient can open the new organization once", ctx do
    email = unique_user_email()

    :ok =
      GearedCloud.Waitlist.receive_event(%{
        "eventName" => "contact.mailingList.subscribed",
        "eventTime" => 100,
        "mailingList" => %{"id" => "cmy5u8lkbs9lp0lx84rgq4r23"},
        "contactIdentity" => %{"id" => "signup", "email" => email}
      })

    [signup] = GearedCloud.Waitlist.list()
    send_invite(email)
    assert :ok = GearedCloud.Waitlist.invite(signup.id, signup.event_time, "New org", ctx.user)
    payload = %{email: email, secret: "test-token"}
    assert post(ctx.conn, ~p"/cloud/invitation", invitation: payload).status == 404
    {start, params} = follow_invitation(ctx.conn, email)
    Req.Test.stub(WorkOS, &success(&1, ctx.user.email, true))
    denied = get(start, ~p"/cloud/workos/callback", params)
    assert redirected_to(denied) == "/cloud/login"
    refute get_session(denied, :cloud_session)
    {start, params} = follow_invitation(ctx.conn, email)
    Req.Test.stub(WorkOS, &success(&1, email, true))
    result = get(start, ~p"/cloud/workos/callback", params)
    assert redirected_to(result) == "/"
    assert [%{id: id, role: "owner"}] = Organizations.list(%Login{email: email})
    assert get_session(result, :tenant_id) == id

    assert redirected_to(get(ctx.conn, ~p"/cloud/workos/invitation?invitation_token=test-token")) ==
             "/cloud/login"
  end

  test "revocation during sign-in prevents a member from joining", ctx do
    email = unique_user_email()
    owner = %Login{email: ctx.user.email}
    send_invite(email)

    {:ok, invite} =
      GearedCloud.MemberInvitations.invite(owner, ctx.slug, %{email: email, role: "member"})

    {start, params} = follow_invitation(ctx.conn, email)

    assert post(ctx.conn, ~p"/cloud/member-invitation",
             invitation: %{secret: "test-token", email: email}
           ).status == 404

    {:ok, _} = GearedCloud.MemberInvitations.revoke(owner, ctx.slug, invite.id)
    Req.Test.stub(WorkOS, &success(&1, email, true))
    assert redirected_to(get(start, ~p"/cloud/workos/callback", params)) == "/cloud/login"
    refute Organizations.member?(%Login{email: email})
  end

  test "a rejected member invite stays visible and only the retry can grant access", ctx do
    email = unique_user_email()
    owner = %Login{email: ctx.user.email}
    Req.Test.stub(WorkOS, &send_resp(&1, 503, "Unavailable"))

    assert {:error, :delivery_failed} =
             GearedCloud.MemberInvitations.invite(owner, ctx.slug, %{email: email, role: "member"})

    assert [%{delivery: :failed} = failed] = GearedCloud.MemberInvitations.list(owner, ctx.slug)

    assert {:error, :invalid} =
             GearedCloud.MemberInvitations.accept_hash(failed.token_hash, email)

    Req.Test.stub(WorkOS, &success(&1, ctx.user.email, true))
    logged = get(ctx.start, ~p"/cloud/workos/callback", ctx.params)
    page = get(logged, ~p"/o/#{ctx.slug}") |> html_response(200) |> LazyHTML.from_document()
    assert LazyHTML.query(page, "#invitation-#{failed.id}") |> LazyHTML.text() =~ "Send failed"
    send_invite(email)
    {:ok, sent} = GearedCloud.MemberInvitations.resend(owner, ctx.slug, failed.id)
    assert sent.delivery == :submitted
    assert {:ok, _} = GearedCloud.MemberInvitations.accept("test-token", email)
    assert [] = GearedCloud.MemberInvitations.list(owner, ctx.slug)
  end

  test "an owner can only redeem a successful submission after a failed attempt", ctx do
    email = unique_user_email()
    {:ok, request} = GearedCloud.request(%{email: email, organization: "Another"}, ctx.user)
    :ok = GearedCloud.decide(request.id, "approved", ctx.user)
    Req.Test.stub(WorkOS, &send_resp(&1, 429, "Rate limited"))
    assert :delivery_failed = GearedCloud.Invitation.deliver(request.id, ctx.user)
    %{invitation: failed} = Enum.find(GearedCloud.Invitation.list(), &(&1.id == request.id))
    assert failed.delivery == :failed
    assert {:error, :invalid} = GearedCloud.Invitation.accept_hash(failed.token_hash, email)
    send_invite(email)
    assert :ok = GearedCloud.Invitation.deliver(request.id, ctx.user)
    assert {:ok, _} = GearedCloud.Invitation.accept("test-token", email)
  end

  defp success(conn, email, verified) do
    claims =
      Base.url_encode64(JSON.encode!(%{sid: "session_test", sub: "user_test"}), padding: false)

    Req.Test.json(conn, %{
      user: %{id: "user_test", email: email, email_verified: verified},
      access_token: "header.#{claims}.sig",
      refresh_token: "unused"
    })
  end

  test "verified members open their only organization and logout ends both sessions", ctx do
    Req.Test.stub(WorkOS, fn conn ->
      assert conn.request_path == "/user_management/authenticate"
      {:ok, body, conn} = read_body(conn)

      %{"code_verifier" => verifier, "code" => "test", "grant_type" => "authorization_code"} =
        JSON.decode!(body)

      assert Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false) ==
               ctx.query["code_challenge"]

      success(conn, ctx.user.email, true)
    end)

    result = get(ctx.start, ~p"/cloud/workos/callback", ctx.params)
    assert redirected_to(result) == "/"
    refute get_session(result, :workos_grant)
    assert [%{id: id}] = Organizations.list(%Login{email: ctx.user.email})
    assert get_session(result, :tenant_id) == id
    secret = get_session(result, :cloud_session)
    assert Login.identity(secret).email == ctx.user.email
    logout = delete(result, ~p"/users/log-out")
    uri = URI.parse(redirected_to(logout))
    assert uri.host == "api.workos.com"
    assert URI.decode_query(uri.query)["session_id"] == "session_test"
    refute Login.identity(secret)
  end

  test "a regular login with multiple organizations keeps the chooser", ctx do
    {:ok, request} =
      GearedCloud.request(%{email: ctx.user.email, organization: "Second"}, ctx.user)

    :ok = GearedCloud.decide(request.id, "approved", ctx.user)
    {:ok, _} = Organizations.reserve(request)
    Req.Test.stub(WorkOS, &success(&1, ctx.user.email, true))
    result = get(ctx.start, ~p"/cloud/workos/callback", ctx.params)
    assert redirected_to(result) == "/o"
    refute get_session(result, :tenant_id)
  end

  test "a callback requires the original browser and a fresh grant", ctx do
    {state, verifier, _} = get_session(ctx.start, :workos_grant)
    expired = init_test_session(ctx.conn, workos_grant: {state, verifier, 0})

    for {conn, params} <- [
          {ctx.conn, ctx.params},
          {expired, ctx.params},
          {ctx.start, %{ctx.params | state: "wrong"}}
        ] do
      denied = get(conn, ~p"/cloud/workos/callback", params)
      assert redirected_to(denied) == "/cloud/login"

      if params.state == state do
        refute get_session(denied, :workos_grant)
      else
        assert get_session(denied, :workos_grant) == get_session(ctx.start, :workos_grant)
      end

      refute get_session(denied, :cloud_session)
    end
  end

  test "local login cannot bypass AuthKit and a verified stranger cannot join", ctx do
    assert post(log_in_user(ctx.conn, ctx.user), ~p"/o/#{ctx.slug}/open").status == 404
    assert post(ctx.conn, ~p"/cloud/login", login: %{email: ctx.user.email}).status == 404
    assert post(ctx.conn, ~p"/cloud/login/confirm", login: %{secret: "x"}).status == 404

    for {email, verified} <- [{ctx.user.email, false}, {"unknown@example.org", true}] do
      Req.Test.stub(WorkOS, &success(&1, email, verified))
      result = get(ctx.start, ~p"/cloud/workos/callback", ctx.params)
      assert redirected_to(result) == "/cloud/login"
      refute get_session(result, :cloud_session)
    end
  end
end
