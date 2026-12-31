defmodule GearedCloud.BrowserAuthTest do
  use GearedWeb.ConnCase, async: true

  import Geared.AccountsFixtures
  import Geared.Fixtures, only: [request_log: 1]
  import Phoenix.LiveViewTest
  import Ecto.Query
  alias Geared.{Ingest, Repo, Tenant}
  alias GearedCloud.{Login, Organizations}

  defp organization(user, name) do
    {:ok, request} = GearedCloud.request(%{email: user.email, organization: name}, user)
    :ok = GearedCloud.decide(request.id, "approved", user)
    {:ok, slug} = Organizations.reserve(request)
    Enum.find(Organizations.list(Geared.Accounts.scope_for(user)), &(&1.slug == slug))
  end

  defp login(conn, user) do
    Login.send_link(user.email)
    assert_received {:email, %{subject: "Log in to Geared Cloud", text_body: body}}
    [_, token] = Regex.run(~r{/cloud/login\?secret=(\S+)}, body)
    post(conn, ~p"/cloud/login/confirm", login: %{secret: token})
  end

  test "only a POST switches the dashboard and export to another membership", %{conn: conn} do
    user = user_fixture()
    a = organization(user, "Acme")
    b = organization(user, "Beta")
    other = organization(user_fixture(), "Other")

    for {id, name} <- [{nil, "public-only"}, {a.id, "acme-only"}, {b.id, "beta-only"}] do
      Tenant.run(id, fn -> Ingest.ingest("logs", request_log(name), %{}) end)
    end

    login = login(log_in_user(conn, user), user)
    refute get_session(login, :user_token)
    assert post(login, ~p"/o/original/open").status == 404
    assert post(login, ~p"/o/#{other.slug}/open").status == 404
    opened = post(login, ~p"/o/#{a.slug}/open")
    assert redirected_to(opened) == "/"
    preview = get(opened, ~p"/o/#{b.slug}")
    assert get_session(preview, :tenant_id) == a.id
    csv = get(preview, ~p"/export/sessions") |> response(200)
    assert csv =~ "acme-only"
    refute csv =~ "public-only"
    refute csv =~ "beta-only"
    switched = post(preview, ~p"/o/#{b.slug}/open")
    {:ok, view, _} = live(switched, ~p"/sessions")
    assert has_element?(view, "#session-beta-only")
    refute has_element?(view, "#session-acme-only")
    refute has_element?(view, "#session-public-only")
    assert has_element?(view, "#sidebar-account", "Beta")
    assert has_element?(view, "#nav-link-organizations")
    refute has_element?(view, "a[href^='/operator']")
    Tenant.select(nil)
    logged_out = delete(switched, ~p"/cloud/logout")
    refute get_session(logged_out, :tenant_id)
    refute get_session(logged_out, :cloud_session)
  end

  test "cost line exports and audit records stay with the selected organization", %{conn: conn} do
    user = user_fixture()
    first = organization(user, "First")
    second = organization(user, "Second")

    for {id, email} <- [{first.id, "first@example.org"}, {second.id, "second@example.org"}] do
      Tenant.run(id, fn -> Geared.Fixtures.sessions("web", [{"shared", email, 1.0}]) end)
    end

    opened = post(login(conn, user), ~p"/o/#{first.slug}/open")
    csv = get(opened, ~p"/export/cost-lines?org_id=#{second.id}") |> response(200)
    assert csv =~ "first@example.org"
    refute csv =~ "second@example.org"

    assert [%{action: "Started CSV export for cost-lines"}] =
             Tenant.run(first.id, &Geared.Instance.recent/0)

    assert Tenant.run(second.id, &Geared.Instance.recent/0) == []
    assert Tenant.run(nil, &Geared.Instance.recent/0) == []
  end

  test "missing storage or a missing tenant user never opens the public dashboard", %{conn: conn} do
    user = user_fixture()
    org = organization(user, "Acme")
    conn = log_in_user(conn, user)
    opened = post(conn, ~p"/o/#{org.slug}/open")
    assert get_session(opened, :tenant_id) == org.id
    Tenant.run(org.id, fn -> Repo.delete_all(Geared.Accounts.User) end)
    assert redirected_to(get(opened, ~p"/")) == "/o"
    assert post(conn, ~p"/o/#{org.slug}/open").status == 404
    Repo.delete_all(from r in "organization_database_roles", where: r.org_id == ^org.id)
    Repo.delete_all(from s in "organization_storage", where: s.org_id == ^org.id)
    assert get(opened, ~p"/o/#{org.slug}").status == 404
    assert post(opened, ~p"/o/#{org.slug}/open").status == 404
    assert redirected_to(get(opened, ~p"/export/sessions")) == "/o"
  end

  test "revocation stops live events and requests even with a public login", %{conn: conn} do
    user = user_fixture()
    org = organization(user, "Acme")
    opened = post(log_in_user(conn, user), ~p"/o/#{org.slug}/open")

    for path <-
          ~w(/operator/requests /operator/operators /users/log-in /first-admin /settings/system) do
      assert redirected_to(get(opened, path)) == "/o"
    end

    assert redirected_to(post(opened, ~p"/users/log-in", %{})) == "/o"
    {:ok, view, _} = live(opened, ~p"/admin")
    refute has_element?(view, "#invite-form")
    local = Repo.one!(Geared.Accounts.User)
    refute has_element?(view, "#role-#{local.id}")
    refute has_element?(view, "[phx-click=delete_user]")
    render_change(view, "set_role", %{"row" => %{"user_id" => local.id, "role" => "member"}})
    render_click(view, "delete_user", %{"id" => local.id})
    assert Repo.reload!(local).role == "admin"
    view |> form("#team-form", team: %{name: "Allowed"}) |> render_submit()
    assert has_element?(view, "#teams", "Allowed")
    Repo.delete_all(from m in "memberships", prefix: "public", where: m.org_id == ^org.id)
    view |> form("#team-form", team: %{name: "Forbidden"}) |> render_submit()
    assert_redirect(view, "/o")
    Tenant.select(nil)
    assert Geared.Accounts.list_teams() == []
    assert [%{name: "Allowed"}] = Tenant.run(org.id, &Geared.Accounts.list_teams/0)
    assert redirected_to(get(opened, ~p"/export/sessions")) == "/o"
    assert post(opened, ~p"/o/#{org.slug}/open").status == 404
  end

  test "revocation blocks navigation and activity updates on open pages", %{conn: conn} do
    user = user_fixture()
    org = organization(user, "Acme")
    opened = post(log_in_user(conn, user), ~p"/o/#{org.slug}/open")
    {:ok, navigation, _} = live(opened, ~p"/setup")
    Tenant.select(nil)
    {:ok, updates, _} = live(opened, ~p"/setup")
    Repo.delete_all(from m in "memberships", prefix: "public", where: m.org_id == ^org.id)

    render_patch(navigation, ~p"/setup?step=2")
    assert_redirect(navigation, "/o")
    send(updates.pid, {:ingested, :rollups})
    assert_redirect(updates, "/o")
  end

  test "a revoked Cloud login cannot use an existing connection or a saved cookie", %{conn: conn} do
    user = user_fixture()
    org = organization(user, "Acme")
    opened = post(login(conn, user), ~p"/o/#{org.slug}/open")
    {:ok, view, _} = live(opened, ~p"/account")
    Tenant.select(nil)
    logged_out = delete(opened, ~p"/users/log-out")
    assert redirected_to(logged_out) == "/cloud/login"
    refute get_session(logged_out, :tenant_id)
    refute get_session(logged_out, :cloud_session)
    render_click(view, "revoke", %{"id" => "1"})
    assert_redirect(view, "/o")
    Tenant.select(nil)
    assert redirected_to(get(opened, ~p"/")) == "/o"
    assert redirected_to(get(opened, ~p"/o")) == "/cloud/login"
  end
end
