defmodule Geared.AccountsTest do
  use Geared.DataCase, async: true

  import Geared.AccountsFixtures
  alias Geared.Accounts
  alias Geared.Accounts.{Scope, User, UserToken}

  describe "scope_for/1" do
    test "is open while nobody exists, and nil after the first person" do
      assert Accounts.scope_for(nil) == Scope.open()
      user_fixture()
      assert Accounts.scope_for(nil) == nil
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

  test "removing an admin records the action and blocks a pending export" do
    admin = user_fixture(role: "admin")
    user_fixture(role: "admin")
    scope = Accounts.scope_for(admin)
    assert {:ok, _} = Accounts.delete_user(admin, admin)
    assert {:error, :forbidden} = Accounts.record_export(scope, "sessions")
    assert [%{email: nil, action: action}] = Geared.Instance.recent()
    assert action == "Removed user #{admin.id}"
  end

  describe "ensure_admin/1" do
    test "the configured email cannot restore admin access or add another person" do
      assert {:ok, admin} = Accounts.ensure_admin(" boss@example.com ")
      assert admin.role == "admin"
      assert {:error, :last_admin} = Accounts.update_user_role(admin, "member")
      assert {:error, :last_admin} = Accounts.delete_user(admin)
      user_fixture(role: "admin")
      assert {:ok, _} = Accounts.update_user_role(admin, "member")

      assert {:error, :exists} = Accounts.ensure_admin("boss@example.com")
      assert {:error, :exists} = Accounts.ensure_admin("new@example.com")
      assert Accounts.get_user!(admin.id).role == "member"
      assert Repo.aggregate(User, :count) == 2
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
        lead: Accounts.scope_for(user_fixture(role: "lead")),
        member: Accounts.scope_for(user_fixture(role: "member"))
      }
    end

    test "every role reads the whole org, and the team param counts only with teams", ctx do
      for scope <- [ctx.admin, ctx.lead, ctx.member] do
        assert {:ok, %{teams: :all, chosen_teams: nil}} =
                 filters(scope, %{"team" => "finance"}, :team)
      end

      # A team name that no other async module adds, so no test waits on
      # another in the unique index of the names.
      team_fixture("finance")

      for scope <- [ctx.admin, ctx.lead, ctx.member] do
        assert {:ok, %{teams: ["finance", "web"], chosen_teams: ["finance", "web"]}} =
                 filters(scope, %{"team" => "finance,web,,finance"}, :team)
      end

      assert {:ok, %{teams: :all, agent: "codex"}} =
               filters(ctx.lead, %{"agent" => "codex"}, :team)
    end

    test "admins and leads read any person, a member only their own", ctx do
      for scope <- [ctx.admin, ctx.lead] do
        assert {:ok, %{person: "bo@acme.com", visible: :all}} =
                 filters(scope, %{"person" => "bo@acme.com"}, :person)
      end

      own = ctx.member.user.email
      assert {:ok, %{person: nil}} = filters(ctx.member, %{"person" => "bo@acme.com"}, :team)
      assert {:ok, %{person: ^own, visible: [^own]}} = filters(ctx.member, %{}, :person)
      assert :error = filters(ctx.member, %{"person" => "bo@acme.com"}, :person)
    end
  end
end
