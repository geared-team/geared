defmodule Geared.AccountsTest do
  use Geared.DataCase

  import Geared.AccountsFixtures
  alias Geared.Accounts
  alias Geared.Accounts.{Scope, User, UserToken}

  describe "scope_for/1" do
    test "is open while nobody exists, and nil after the first person" do
      assert Accounts.scope_for(nil) == Scope.open()
      user_fixture()
      assert Accounts.scope_for(nil) == nil
    end

    test "gives an admin all teams and others the names of their teams" do
      admin = user_fixture(role: "admin", teams: ["web"])
      lead = user_fixture(role: "lead", teams: ["web", "api"])

      assert %Scope{role: "admin", teams: :all} = Accounts.scope_for(admin)
      assert %Scope{role: "lead", teams: teams} = Accounts.scope_for(lead)
      assert Enum.sort(teams) == ["api", "web"]
    end
  end

  describe "invite_user/2" do
    test "adds the person and sends a magic link" do
      {:ok, user} =
        Accounts.invite_user(%{email: "ana@example.com", role: "lead"}, &"[T]#{&1}[T]")

      assert user.role == "lead"
      assert user.confirmed_at == nil
      assert_received {:email, %{subject: "Your invitation to Geared"}}
    end

    test "refuses a second invitation for the same email and an unknown role" do
      user = user_fixture()

      assert {:error, changeset} =
               Accounts.invite_user(%{email: user.email, role: "member"}, & &1)

      assert "has already been taken" in errors_on(changeset).email

      assert {:error, changeset} =
               Accounts.invite_user(%{email: "x@example.com", role: "owner"}, & &1)

      assert "is invalid" in errors_on(changeset).role
    end
  end

  describe "ensure_admin/1" do
    test "adds the admin once and promotes an existing person" do
      Accounts.ensure_admin("boss@example.com")
      Accounts.ensure_admin("boss@example.com")
      assert [%User{role: "admin"}] = Repo.all(User)

      member = user_fixture(role: "member")
      Accounts.ensure_admin(member.email)
      assert Accounts.get_user_by_email(member.email).role == "admin"
    end
  end

  describe "login_user_by_magic_link/1" do
    test "confirms an invited person and expires all their tokens" do
      user = unconfirmed_user_fixture()
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)

      assert {:ok, {user, [%{token: _}, %{token: _}]}} =
               Accounts.login_user_by_magic_link(encoded_token)

      assert user.confirmed_at
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "deletes only the used link of a confirmed person" do
      user = user_fixture()
      {encoded_token, hashed_token} = generate_user_magic_link_token(user)
      session_token = Accounts.generate_user_session_token(user)

      assert {:ok, {_user, []}} = Accounts.login_user_by_magic_link(encoded_token)
      refute Repo.get_by(UserToken, token: hashed_token)
      assert Accounts.get_user_by_session_token(session_token)
      assert {:error, :not_found} = Accounts.login_user_by_magic_link(encoded_token)
    end

    test "refuses an expired link and a malformed token" do
      user = user_fixture()
      {encoded_token, hashed_token} = generate_user_magic_link_token(user)
      offset_user_token(hashed_token, -16, :minute)

      assert {:error, :not_found} = Accounts.login_user_by_magic_link(encoded_token)
      assert {:error, :not_found} = Accounts.login_user_by_magic_link("not base64 !")
    end
  end

  describe "get_user_by_session_token/1" do
    test "returns the user, and nothing after 14 days" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)

      assert {session_user, _} = Accounts.get_user_by_session_token(token)
      assert session_user.id == user.id

      offset_user_token(token, -15, :day)
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "analytics_filters/3" do
    defp filters(user, params, level), do: Accounts.analytics_filters(user, params, level)

    setup do
      %{
        admin: Scope.open(),
        lead: Accounts.scope_for(user_fixture(role: "lead", teams: ["web", "api"])),
        member: Accounts.scope_for(user_fixture(role: "member", teams: ["web"]))
      }
    end

    test "an admin reads all teams or the one asked for", %{admin: admin} do
      assert {:ok, %{teams: :all, person: nil, agent: nil}} = filters(admin, %{}, :team)

      assert {:ok, %{teams: ["ops"], agent: "codex"}} =
               filters(admin, %{"team" => "ops", "agent" => "codex"}, :team)

      assert {:ok, %{teams: ["ops", "web"], chosen_teams: ["ops", "web"]}} =
               filters(admin, %{"team" => "ops,web,,ops"}, :team)

      assert {:ok, %{person: "bo@acme.com"}} =
               filters(admin, %{"person" => "bo@acme.com"}, :person)
    end

    test "a lead reads only their teams, people included", %{lead: lead} do
      assert {:ok, %{teams: teams}} = filters(lead, %{"team" => ""}, :team)
      assert Enum.sort(teams) == ["api", "web"]
      assert {:ok, %{teams: ["api"]}} = filters(lead, %{"team" => "api"}, :team)
      assert :error = filters(lead, %{"team" => "ops"}, :team)
      assert {:ok, %{teams: ["web", "api"]}} = filters(lead, %{"team" => "web, api"}, :team)
      assert :error = filters(lead, %{"team" => "web,ops"}, :team)

      assert {:ok, %{teams: [_, _], person: "bo@acme.com"}} =
               filters(lead, %{"person" => "bo@acme.com"}, :person)
    end

    test "a member reads team aggregates and only their own person data", %{member: member} do
      own = member.user.email

      assert {:ok, %{teams: ["web"], person: nil}} =
               filters(member, %{"person" => "bo@acme.com"}, :team)

      assert {:ok, %{teams: ["web"], person: ^own}} = filters(member, %{}, :person)
      assert {:ok, %{person: ^own}} = filters(member, %{"person" => own}, :person)
      assert :error = filters(member, %{"person" => "bo@acme.com"}, :person)
      assert :error = filters(member, %{"team" => "api"}, :team)
    end
  end
end
