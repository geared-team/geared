defmodule GearedCloud.MemberInvitationsTest do
  use GearedWeb.ConnCase, async: true
  import Geared.AccountsFixtures
  alias Geared.{Accounts.User, Repo}

  alias GearedCloud.{
    Login,
    MemberInvitation,
    MemberInvitations,
    Members,
    Membership,
    Organization,
    Organizations,
    Storage
  }

  defp organization(user, name) do
    {:ok, request} = GearedCloud.request(%{email: user.email, organization: name}, user)
    :ok = GearedCloud.decide(request.id, "approved", user)
    {:ok, slug} = Organizations.reserve(request)
    Repo.get_by!(Organization, slug: slug)
  end

  setup %{conn: conn} do
    owner = user_fixture()
    org = organization(owner, "North")
    %{owner: Geared.Accounts.scope_for(owner), org: org, owner_conn: log_in_user(conn, owner)}
  end

  defp secret do
    assert_received {:email, %{subject: "Join an organization on Geared Cloud", text_body: body}}
    [_, token] = Regex.run(~r{/cloud/member-invitation\?secret=(\S+)}, body)
    token
  end

  test "an existing Cloud login joins another organization with only the invited role", %{
    conn: conn,
    owner_conn: owner_conn,
    owner: owner,
    org: org
  } do
    user = user_fixture()
    other = organization(user, "South")
    Login.send_link(user.email)
    assert_received {:email, %{subject: "Log in to Geared Cloud", text_body: body}}
    [_, token] = Regex.run(~r{/cloud/login\?secret=(\S+)}, body)
    login = post(conn, ~p"/cloud/login/confirm", login: %{secret: token})
    assert get(owner_conn, ~p"/o/#{org.slug}") |> html_response(200) =~ ~s(id="invite-member")
    path = ~p"/o/#{org.slug}/invitations"
    attrs = %{email: String.upcase(user.email), role: "admin", org_id: other.id}
    assert redirected_to(post(owner_conn, path, invitation: attrs)) == ~p"/o/#{org.slug}"
    token = secret()
    payload = %{secret: token, email: user.email, role: "owner", org_id: other.id}

    assert get(login, ~p"/cloud/member-invitation?secret=#{token}") |> html_response(200) =~
             "accept-member-invitation"

    assert post(owner_conn, ~p"/cloud/member-invitation", invitation: payload).status == 422
    assert redirected_to(post(login, ~p"/cloud/member-invitation", invitation: payload)) == "/o"
    assert {:error, :invalid} = MemberInvitations.accept(token, user.email)

    assert {:ok, %{history: [%{action: :joined, new_role: "admin"} = event]}} =
             Members.list(owner, org.slug)

    assert event.actor_email == user.email
    assert {:ok, %{history: []}} = Members.list(Geared.Accounts.scope_for(user), other.slug)

    assert [%{role: "admin"}, %{role: "owner"}] =
             Organizations.list(Login.identity(get_session(login, :cloud_session)))

    assert Repo.get_by!(User, [email: user.email], prefix: Storage.prefix(org.id)).role == "admin"

    assert Repo.get_by!(User, [email: user.email], prefix: Storage.prefix(other.id)).role ==
             "admin"

    refute get(login, ~p"/o/#{org.slug}") |> html_response(200) =~ "invite-member"

    assert post(login, path, invitation: %{email: "new@example.org", role: "member"}).status ==
             404

    assert get_session(post(login, ~p"/o/#{org.slug}/open"), :tenant_id) == org.id
  end

  test "only the owner can rotate or revoke a link within its organization", %{
    owner: owner,
    owner_conn: conn,
    org: org
  } do
    other = organization(owner.user, "West")
    email = "new@example.org"
    assert {:error, _} = MemberInvitations.invite(owner, org.slug, %{email: email, role: "owner"})

    assert {:error, :member} =
             MemberInvitations.invite(owner, org.slug, %{email: owner.user.email, role: "member"})

    {:ok, invite} = MemberInvitations.invite(owner, org.slug, %{email: email, role: "lead"})
    token = secret()
    assert DateTime.diff(invite.expires_at, invite.inserted_at) in 172_799..172_800
    assert {:error, _} = MemberInvitations.invite(owner, org.slug, %{email: email, role: "admin"})
    assert {:error, _} = MemberInvitations.revoke(owner, other.slug, invite.id)
    assert {:error, _} = MemberInvitations.resend(owner, other.slug, invite.id)
    assert {:error, :invalid} = MemberInvitations.accept(token, "other@example.org")
    html = get(conn, ~p"/o/#{org.slug}") |> html_response(200) |> LazyHTML.from_document()
    assert Enum.any?(LazyHTML.query(html, "#pending-invitations"))
    path = ~p"/o/#{org.slug}/invitations/#{invite.id}"

    assert LazyHTML.query(html, "#resend-#{invite.id}") |> LazyHTML.attribute("data-to") == [
             path <> "/resend"
           ]

    assert LazyHTML.query(html, "#revoke-#{invite.id}") |> LazyHTML.attribute("data-to") == [path]
    post(conn, ~p"/o/#{org.slug}/invitations/#{invite.id}/resend", role: "admin")
    replacement = secret()
    assert {:error, :invalid} = MemberInvitations.accept(token, email)
    assert [%{role: "lead", id: id}] = MemberInvitations.list(owner, org.slug)
    delete(conn, ~p"/o/#{org.slug}/invitations/#{id}")
    assert {:error, :invalid} = MemberInvitations.accept(replacement, email)
    refute Repo.get_by(Membership, email: email)
  end

  test "a new recipient joins only the invited tenant without a public account", %{
    conn: conn,
    owner: owner,
    org: org
  } do
    email = "member@example.org"
    {:ok, _} = MemberInvitations.invite(owner, org.slug, %{email: email, role: "member"})
    payload = %{email: email, secret: secret(), role: "admin"}

    assert redirected_to(post(conn, ~p"/cloud/member-invitation", invitation: payload)) ==
             "/cloud/login"

    refute Repo.get_by(User, email: email)
    assert Repo.get_by!(User, [email: email], prefix: Storage.prefix(org.id)).role == "member"
    assert Repo.get_by!(Membership, org_id: org.id, email: email).role == "member"
  end

  test "expiration, local conflicts and loss of owner rights prevent a grant", %{
    owner: owner,
    org: org
  } do
    email = "new@example.org"
    {:ok, invite} = MemberInvitations.invite(owner, org.slug, %{email: email, role: "member"})
    token = secret()
    Repo.update!(Ecto.Changeset.change(invite, expires_at: DateTime.utc_now(:second)))
    assert {:error, :invalid} = MemberInvitations.accept(token, email)
    {:ok, renewed} = MemberInvitations.resend(owner, org.slug, invite.id)
    token = secret()
    local = Repo.insert!(%User{email: email, role: "admin"}, prefix: Storage.prefix(org.id))
    assert {:error, :invalid} = MemberInvitations.accept(token, email)
    refute Repo.get_by(Membership, email: email)
    refute Repo.get!(MemberInvitation, renewed.id).accepted_at
    assert {:ok, %{history: []}} = Members.list(owner, org.slug)
    Repo.delete!(local)
    Repo.delete!(Repo.get_by!(Membership, org_id: org.id, email: owner.user.email))
    assert {:error, :invalid} = MemberInvitations.accept(token, email)
    refute Repo.get_by(Membership, email: email)
  end

  test "suspension blocks both a pending invitation and owner actions", %{owner: owner, org: org} do
    email = "waiting@example.org"
    {:ok, invite} = MemberInvitations.invite(owner, org.slug, %{email: email, role: "member"})
    token = secret()
    Repo.update!(Ecto.Changeset.change(org, suspended_at: DateTime.utc_now(:second)))
    assert {:error, :invalid} = MemberInvitations.accept(token, email)
    assert {:error, :forbidden} = Members.list(owner, org.slug)
    refute Repo.reload!(invite).accepted_at
  end
end
