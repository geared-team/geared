defmodule GearedCloud.InvitationTest do
  use GearedWeb.ConnCase, async: true
  import Geared.AccountsFixtures
  import Phoenix.LiveViewTest
  import Ecto.Query
  alias GearedCloud.{Operator, Invitation, Organizations}
  alias Geared.{Accounts, Repo}

  defp secret(email) do
    assert_received {:email,
                     %{
                       to: [{"", ^email}],
                       subject: "Your Geared Cloud invitation",
                       text_body: text
                     }}

    [_, token] = Regex.run(~r{/cloud/invitation\?secret=(\S+)}, text)
    token
  end

  test "the owner must use the latest invitation and confirm the recipient", %{conn: conn} do
    user = user_fixture()
    {:ok, _} = Operator.bootstrap(user.email)
    email = "new.owner@example.invalid"
    {:ok, request} = GearedCloud.request(%{email: email, organization: "Acme"}, user)
    assert {:error, :not_approved} = Invitation.deliver(request.id, user)
    :ok = GearedCloud.decide(request.id, "approved", user)
    {:ok, view, _} = live(log_in_user(conn, user), ~p"/operator/requests")
    view |> element("#send-#{request.id}") |> render_click()
    original = secret(email)
    view |> element("#send-#{request.id}") |> render_click()
    latest = secret(email)
    assert {:error, :invalid} = Invitation.accept(original, email)
    assert {:error, :invalid} = Invitation.accept(latest, "other@example.invalid")
    assert get(conn, ~p"/cloud/invitation?secret=#{latest}").status == 200
    params = %{invitation: %{email: email, secret: latest}}
    assert post(conn, ~p"/cloud/invitation", params).status == 200
    assert post(conn, ~p"/cloud/invitation", params).status == 422
    assert {:error, :accepted} = Invitation.deliver(request.id, user)
    assert Repo.one(from m in "memberships", where: m.email == ^email, select: m.role) == "owner"
    refute Accounts.get_user_by_email(email)

    assert post(conn, ~p"/cloud/login", login: %{email: email}).status == 302
    assert_received {:email, %{subject: "Log in to Geared Cloud", text_body: body}}
    [_, token] = Regex.run(~r{/cloud/login\?secret=(\S+)}, body)
    assert get(conn, ~p"/cloud/login?secret=#{token}").status == 200
    login = post(conn, ~p"/cloud/login/confirm", login: %{secret: token})
    assert redirected_to(login) == "/o"

    assert redirected_to(post(conn, ~p"/cloud/login/confirm", login: %{secret: token})) ==
             "/cloud/login"

    assert get(login, ~p"/o").status == 200
    assert get(login, ~p"/o/original").status == 404
    assert redirected_to(get(login, ~p"/sessions")) == "/o"
    assert redirected_to(get(login, ~p"/operator/requests")) == "/o"
    assert delete(login, ~p"/cloud/logout").status == 302
    assert redirected_to(get(login, ~p"/o")) == "/cloud/login"
  end

  test "expired and revoked links cannot create organizations" do
    user = user_fixture()
    email = unique_user_email()
    {:ok, request} = GearedCloud.request(%{email: email, organization: "Acme"}, user)
    :ok = GearedCloud.decide(request.id, "approved", user)
    :ok = Invitation.deliver(request.id, user)
    token = secret(email)
    Repo.update_all(Invitation, set: [expires_at: DateTime.add(DateTime.utc_now(:second), -1)])
    assert {:error, :invalid} = Invitation.accept(token, email)
    :ok = Invitation.deliver(request.id, user)
    token = secret(email)
    [row] = Invitation.list()
    assert :ok = Invitation.revoke(row.invitation.id, user)
    assert {:error, :invalid} = Invitation.accept(token, email)
    refute Repo.exists?(from o in "organizations", where: o.request_id == ^request.id)
  end

  test "the same team and session identifiers remain independent across organizations", %{
    conn: conn
  } do
    operator = user_fixture()
    user = user_fixture()
    other = user_fixture()
    scope = Accounts.scope_for(user)

    [a, b] =
      for {name, owner, count} <- [{"Acme", user, 1}, {"Beta", other, 2}] do
        {:ok, r} = GearedCloud.request(%{email: owner.email, organization: name}, operator)
        :ok = GearedCloud.decide(r.id, "approved", operator)
        :ok = Invitation.deliver(r.id, operator)
        {:ok, slug} = Invitation.accept(secret(owner.email), owner.email)
        [org] = Organizations.list(Accounts.scope_for(owner))

        Geared.Tenant.run(org.id, fn ->
          Repo.insert_all(
            Geared.Activity.SessionFacts,
            for(i <- 1..count, do: %{team: "Search", session_id: "session-#{i}"})
          )
        end)

        assert org.slug == slug
        org
      end

    assert {:ok, %{rows: [{"Search", 1}]}} = Organizations.snapshot(scope, a.slug)
    assert {:error, :not_found} = Organizations.snapshot(scope, b.slug)
    conn = log_in_user(conn, user)
    assert get(conn, ~p"/o/#{b.slug}").status == 404
    now = DateTime.utc_now(:second)

    Repo.insert_all("memberships", [
      %{org_id: b.id, email: user.email, role: "member", inserted_at: now, updated_at: now}
    ])

    assert {:ok, %{rows: [{"Search", 2}], org: %{role: "member"}}} =
             Organizations.snapshot(scope, b.slug)

    assert {:ok, %{rows: [{"Search", 1}], org: %{role: "owner"}}} =
             Organizations.snapshot(scope, a.slug)

    assert get(conn, ~p"/o/#{b.slug}").status == 200
    Repo.delete_all(from m in "memberships", where: m.org_id == ^b.id and m.email == ^user.email)
    assert get(conn, ~p"/o/#{b.slug}").status == 404
  end
end
