defmodule GearedCloud.MembersTest do
  use GearedWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Accounts.User, Repo, Tenant}
  alias GearedCloud.{Login, MemberInvitations, Members, Membership, Organizations, Storage}

  defp organization(owner, name) do
    {:ok, request} = GearedCloud.request(%{email: owner.email, organization: name}, owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = Organizations.reserve(request)
    Repo.get_by!(GearedCloud.Organization, slug: slug)
  end

  defp join(owner, org, email) do
    {:ok, _} = MemberInvitations.invite(owner, org.slug, %{email: email, role: "member"})
    assert_received {:email, %{subject: "Join an organization on Geared Cloud", text_body: body}}
    [_, token] = Regex.run(~r{/cloud/member-invitation\?secret=(\S+)}, body)
    assert {:ok, _} = MemberInvitations.accept(token, email)
    Repo.get_by!(Membership, org_id: org.id, email: email)
  end

  defp local(org, email), do: Repo.get_by!(User, [email: email], prefix: Storage.prefix(org.id))

  setup %{conn: conn} do
    user = user_fixture()
    owner = Accounts.scope_for(user)
    org = organization(user, "North")
    person = user_fixture()
    member = join(owner, org, person.email)
    %{org: org, owner: owner, member: member, person: person, owner_conn: log_in_user(conn, user)}
  end

  defp history(owner, org) do
    {:ok, %{history: history}} = Members.list(owner, org.slug)
    history
  end

  defp page(conn, org) do
    get(conn, ~p"/o/#{org.slug}") |> html_response(200) |> LazyHTML.from_document()
  end

  test "only the owner sees successful opens and membership changes for this organization", %{
    org: org,
    owner: owner,
    member: member,
    person: person,
    owner_conn: conn
  } do
    other = organization(owner.user, "South")
    visitor = log_in_user(build_conn(), person)
    assert Enum.empty?(LazyHTML.query(page(visitor, org), "#organization-history"))
    assert [%{action: :joined} = joined] = history(owner, org)
    assert redirected_to(post(visitor, ~p"/o/#{org.slug}/open")) == ~p"/"
    assert {:ok, _} = Members.change_role(owner, org.slug, member.id, "admin")
    assert {:ok, _} = Members.change_role(owner, org.slug, member.id, "admin")
    assert {:error, :forbidden} = Members.list(%Login{email: person.email}, org.slug)
    assert {:ok, _} = Members.remove(owner, org.slug, member.id)
    assert response(post(visitor, ~p"/o/#{org.slug}/open"), 404)

    assert [removed, changed, opened, ^joined] = history(owner, org)
    assert removed.action == :removed
    assert removed.actor_email == owner.user.email
    assert removed.member_email == person.email
    assert %{action: :role_changed, previous_role: "member", new_role: "admin"} = changed
    assert changed.member_email == person.email
    assert opened.action == :opened
    assert opened.actor_email == person.email
    assert history(owner, other) == []
    html = page(conn, org)

    for event <- [removed, changed, opened, joined] do
      assert LazyHTML.query(html, "#organization-history #event-#{event.id}") |> LazyHTML.text() =~
               person.email
    end
  end

  test "only the owner can assign a local role to another member of this organization", %{
    org: org,
    owner: owner,
    member: member,
    owner_conn: conn
  } do
    other = organization(owner.user, "South")
    foreign = join(owner, other, member.email)
    self_id = Repo.get_by!(Membership, org_id: org.id, role: "owner").id

    for id <- [self_id, foreign.id] do
      assert {:error, :forbidden} = Members.change_role(owner, org.slug, id, "member")
      assert {:error, :forbidden} = Members.remove(owner, org.slug, id)
      assert {:error, :forbidden} = Members.transfer_ownership(owner, org.slug, id)
    end

    assert {:error, :invalid_role} = Members.change_role(owner, org.slug, member.id, "owner")
    assert [%{action: :joined}] = history(owner, org)
    assert Repo.reload!(member).role == "member"
    html = page(conn, org)
    assert [_] = LazyHTML.query(html, "#change-role-#{member.id}") |> Enum.to_list()
    assert [] = LazyHTML.query(html, "#remove-#{self_id}") |> Enum.to_list()
    path = ~p"/o/#{org.slug}/members/#{member.id}"
    assert redirected_to(patch(conn, path, member: %{role: "admin"})) == ~p"/o/#{org.slug}"
    assert Repo.reload!(member).role == "admin"
    assert local(org, member.email).role == "admin"
    assert local(other, member.email).role == "member"
    admin = %Login{email: member.email}
    assert {:error, :forbidden} = Members.transfer_ownership(admin, org.slug, member.id)
    assert {:error, :forbidden} = Members.remove(admin, org.slug, self_id)
    assert {:error, :forbidden} = Members.change_role(admin, org.slug, member.id, "lead")
  end

  test "removal invalidates the open dashboard, local sessions and personal ingest tokens only here",
       %{
         org: org,
         owner: owner,
         member: member,
         owner_conn: conn,
         person: person
       } do
    other = organization(owner.user, "South")
    join(owner, other, member.email)
    opened = post(log_in_user(build_conn(), person), ~p"/o/#{org.slug}/open")
    assert get_session(opened, :tenant_id) == org.id
    user = local(org, member.email)

    {session, token, shared, token_id} =
      Tenant.run(org.id, fn ->
        {:ok, token, personal} = Accounts.create_ingest_token(user, %{name: "Laptop"})
        {:ok, shared, _} = Accounts.create_ingest_token(nil, %{name: "Shared"})
        {Accounts.generate_user_session_token(user), token, shared, personal.id}
      end)

    assert {:ok, _} = Accounts.ingest_stamp(token)

    assert redirected_to(delete(conn, ~p"/o/#{org.slug}/members/#{member.id}")) ==
             ~p"/o/#{org.slug}"

    assert [%{email: actor, action: action} | _] = Tenant.run(org.id, &Geared.Instance.recent/0)
    assert actor == owner.user.email
    assert action == "Revoked ingestion token #{token_id}"
    assert [] == Tenant.run(other.id, &Geared.Instance.recent/0)

    refute Repo.reload(member)
    refute Repo.get(User, user.id, prefix: Storage.prefix(org.id))
    refute Tenant.run(org.id, fn -> Accounts.get_user_by_session_token(session) end)
    assert :error = Accounts.ingest_stamp(token)
    assert {:ok, %{}} = Accounts.ingest_stamp(shared)
    assert local(other, member.email).role == "member"
    assert Repo.get!(User, person.id).email == member.email
    assert redirected_to(get(opened, ~p"/export/sessions")) == "/o"

    replacement = join(owner, org, member.email)
    assert {:error, :forbidden} = Members.change_role(owner, org.slug, member.id, "admin")
    assert Repo.reload!(replacement).role == "member"
    assert :error = Accounts.ingest_stamp(token)
  end

  test "transfer replaces the owner and permanently cancels their pending grants", %{
    org: org,
    owner: owner,
    member: member,
    owner_conn: conn
  } do
    {:ok, invite} =
      MemberInvitations.invite(owner, org.slug, %{email: "pending@example.org", role: "admin"})

    assert redirected_to(post(conn, ~p"/o/#{org.slug}/members/#{member.id}/transfer")) ==
             ~p"/o/#{org.slug}"

    former = Repo.get_by!(Membership, org_id: org.id, email: owner.user.email)
    assert former.role == "admin"
    assert local(org, former.email).role == "admin"
    assert local(org, member.email).role == "admin"
    assert {:error, :forbidden} = Members.remove(owner, org.slug, member.id)
    assert {:error, :forbidden} = Members.transfer_ownership(owner, org.slug, former.id)
    assert Enum.empty?(LazyHTML.query(page(conn, org), "#organization-history"))
    new_owner = %Login{email: member.email}
    assert [event, %{action: :joined}] = history(new_owner, org)
    assert event.action == :ownership_transferred
    assert event.actor_email == former.email
    assert event.member_email == member.email
    assert {:ok, _} = Members.transfer_ownership(new_owner, org.slug, former.id)
    assert Repo.reload!(invite).revoked_at
    assert [original] = Repo.all_by(Membership, org_id: org.id, role: "owner")
    assert original.id == former.id
  end

  test "a stale local account cannot open the dashboard or receive ownership", %{
    org: org,
    owner: owner,
    member: member,
    person: person
  } do
    Repo.delete!(local(org, member.email))
    visitor = log_in_user(build_conn(), person)
    assert response(post(visitor, ~p"/o/#{org.slug}/open"), 404)
    assert {:error, :forbidden} = Members.transfer_ownership(owner, org.slug, member.id)
    assert [%{action: :joined}] = history(owner, org)
    assert Repo.get_by!(Membership, org_id: org.id, role: "owner").email == owner.user.email
  end

  test "a demoted admin cannot submit an open dashboard form", %{
    owner: owner,
    org: org,
    member: member,
    person: person
  } do
    assert {:ok, _} = Members.change_role(owner, org.slug, member.id, "admin")
    opened = post(log_in_user(build_conn(), person), ~p"/o/#{org.slug}/open")
    {:ok, view, _} = live(opened, ~p"/admin")
    Tenant.select(nil)
    assert {:ok, _} = Members.change_role(owner, org.slug, member.id, "member")
    view |> form("#team-form", team: %{name: "Forbidden"}) |> render_submit()
    assert_redirect(view, "/o")
    assert Tenant.run(org.id, &Accounts.list_teams/0) == []
  end
end
