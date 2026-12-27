defmodule GearedCloud.SyncHealthTest do
  use GearedWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts.User, Integrations, Outcomes, Repo, Tenant}
  alias GearedCloud.{Membership, Organization, Organizations, SyncHealth}

  defp organization(owner, name) do
    {:ok, request} = GearedCloud.request(%{email: owner.email, organization: name}, owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = Organizations.reserve(request)
    Repo.get_by!(Organization, slug: slug)
  end

  setup do
    owner = user_fixture()
    %{owner: owner, org: organization(owner, "North")}
  end

  test "an empty success clears an admin alert and preserves isolation", %{
    conn: conn,
    owner: owner,
    org: org
  } do
    other = organization(owner, "South")
    opened = post(log_in_user(conn, owner), ~p"/o/#{org.slug}/open")

    Tenant.run(org.id, fn ->
      assert %{outcome: :never, last_success_at: nil} = SyncHealth.current()
      assert %{errors: [{:github, :no_token}]} = Outcomes.sync()
      assert %{outcome: :failed, last_success_at: nil} = SyncHealth.current()
    end)

    assert %{outcome: :never} = Tenant.run(other.id, &SyncHealth.current/0)
    {:ok, view, _} = live(opened, ~p"/data-health")
    Tenant.select(nil)
    {:ok, setup, _} = live(opened, ~p"/setup/organization")
    assert has_element?(setup, "#organization-sync-alert a[href='/settings/integrations']")
    assert has_element?(view, "#health-github-alert a[href='/settings/integrations']")
    assert has_element?(view, "#health-github a[href='/settings/integrations']")
    refute has_element?(view, "#health-github", "GEARED_GITHUB_TOKEN")

    Tenant.select(org.id)
    SyncHealth.track(fn -> %{errors: [{"private", :denied}], fetched: 1, commit_links: 0} end)

    assert has_element?(view, "#health-github-alert", "completed with errors")
    refute has_element?(view, "#health-github-alert", "private")
    assert has_element?(setup, "#organization-sync-alert", "incomplete")
    refute has_element?(setup, "#organization-sync-alert", "private")

    {:ok, _} = Integrations.save(Repo.one!(User), :github, %{"token" => "fake"})
    assert %{errors: [], fetched: 0} = Outcomes.sync()
    refute has_element?(view, "#health-github-alert")
    refute has_element?(setup, "#organization-sync-alert")
    assert %{outcome: :success, last_success_at: %DateTime{}} = SyncHealth.current()
  end

  test "partial results and exceptions retain the previous success", %{org: org} do
    Tenant.run(org.id, fn ->
      {:ok, _} = Integrations.save(Repo.one!(User), :github, %{"token" => "fake"})
      Outcomes.sync()
      assert %{last_success_at: %DateTime{} = at} = SyncHealth.current()

      SyncHealth.track(fn -> %{errors: [{"private", :denied}], fetched: 1, commit_links: 0} end)
      assert SyncHealth.current() == %{outcome: :partial, last_success_at: at}

      assert_raise RuntimeError, "private", fn -> SyncHealth.track(fn -> raise "private" end) end
      assert SyncHealth.current() == %{outcome: :failed, last_success_at: at}
    end)
  end

  test "a lead cannot see the partial sync alert", %{conn: conn, org: org} do
    lead = user_fixture()
    Repo.insert!(%Membership{org_id: org.id, email: lead.email, role: "lead"})
    opened = log_in_user(conn, lead)

    Tenant.run(org.id, fn ->
      user_fixture(email: lead.email, role: "lead")
      SyncHealth.track(fn -> %{errors: [{"private", :denied}], fetched: 0, commit_links: 1} end)
      assert %{outcome: :partial} = SyncHealth.current()
    end)

    {:ok, view, _} = live(post(opened, ~p"/o/#{org.slug}/open"), ~p"/data-health")
    assert has_element?(view, "#health-github")
    refute has_element?(view, "#health-github-alert")
    refute has_element?(view, "#health-github a[href='/settings/integrations']")
  end
end
