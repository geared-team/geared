defmodule GearedCloud.OnboardingRecoveryTest do
  use GearedWeb.ConnCase, async: false
  import Geared.AccountsFixtures
  import Phoenix.LiveViewTest
  alias Geared.{Accounts.User, Integrations, Operations, Outcomes, Repo, Tenant}
  alias GearedCloud.{GitHubInstallation, Organization, Organizations, SyncHealth}

  defp organization(owner, name) do
    {:ok, request} = GearedCloud.request(%{email: owner.email, organization: name}, owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = Organizations.reserve(request)
    Repo.get_by!(Organization, slug: slug)
  end

  setup %{conn: conn} do
    owner = user_fixture()
    org = organization(owner, "North")
    opened = post(log_in_user(conn, owner), ~p"/o/#{org.slug}/open")
    %{conn: opened, owner: owner, org: org}
  end

  test "organization setup tracks each agent and source separately", %{conn: conn, org: org} do
    Tenant.run(org.id, fn ->
      Geared.Ingest.ingest("logs", Geared.Fixtures.request_log("first"))
      Repo.update_all(Geared.Activity.Event, set: [source: "hook"])
    end)

    {:ok, view, _} = live(conn, ~p"/setup/organization")
    assert has_element?(view, "#otel-claude_code", "None yet")

    Tenant.run(org.id, fn ->
      Geared.Ingest.ingest("logs", Geared.Fixtures.request_log("second"))
    end)

    send(view.pid, {:ingested, "otel"})
    assert has_element?(view, "#otel-claude_code", "just now")
    assert has_element?(view, "#otel-codex", "None yet")
  end

  test "a retry shares the scheduler lock and repairs only the selected organization", %{
    conn: conn,
    org: org,
    owner: owner
  } do
    other = organization(owner, "South")

    Tenant.run(org.id, fn ->
      assert %{errors: [{:github, :no_token}]} = Outcomes.sync()
      {:ok, _} = Integrations.save(Repo.one!(User), :github, %{"token" => "fake"})
    end)

    {:ok, view, _} = live(conn, ~p"/setup/organization")
    assert has_element?(view, "#organization-sync-alert")

    Tenant.run(org.id, fn ->
      Operations.exclusive(Outcomes.Scheduler, fn ->
        view |> element("#retry-github-sync") |> render_click()
        render_async(view)
        assert has_element?(view, "#github-sync-result", "Another GitHub sync")
        assert SyncHealth.current().outcome == :failed
      end)
    end)

    render_click(view, "retry_sync", %{"org_id" => other.id})
    render_async(view)
    assert has_element?(view, "#github-sync-result", "completed successfully")
    refute has_element?(view, "#organization-sync-alert")
    assert %{outcome: :success} = Tenant.run(org.id, &SyncHealth.current/0)
    assert %{outcome: :never} = Tenant.run(other.id, &SyncHealth.current/0)
  end

  test "revoking membership blocks a retry on an open page", %{conn: conn, org: org} do
    Tenant.run(org.id, fn ->
      {:ok, _} = Integrations.save(Repo.one!(User), :github, %{"token" => "fake"})
    end)

    {:ok, view, _} = live(conn, ~p"/setup/organization")

    Tenant.run(nil, fn ->
      Repo.delete!(Repo.get_by!(GearedCloud.Membership, [org_id: org.id], prefix: "public"))
    end)

    view |> element("#retry-github-sync") |> render_click()
    assert_redirect(view, "/o")
    assert %{outcome: :never} = Tenant.run(org.id, &SyncHealth.current/0)
  end

  test "a disconnected installation cannot start a sync from a stale page", %{
    conn: conn,
    org: org
  } do
    previous = Application.get_env(:geared, :github_app)
    Application.put_env(:geared, :github_app, [])
    on_exit(fn -> Application.put_env(:geared, :github_app, previous) end)

    app = Repo.insert!(%GitHubInstallation{org_id: org.id, installation_id: 42, account: "north"})
    {:ok, view, _} = live(conn, ~p"/setup/organization")
    render_async(view)

    assert has_element?(
             view,
             "#repair-repository-access[href='https://github.com/settings/installations/42']"
           )

    Repo.delete!(app)
    view |> element("#retry-github-sync") |> render_click()
    render_async(view)
    refute has_element?(view, "#retry-github-sync")
    refute has_element?(view, "#repair-repository-access")
    assert has_element?(view, "#github-sync-result", "Connect GitHub")
    assert %{outcome: :never} = Tenant.run(org.id, &SyncHealth.current/0)
  end
end
