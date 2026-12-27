defmodule GearedCloud.GitHubControllerTest do
  use GearedWeb.ConnCase, async: false
  import Geared.AccountsFixtures
  import Phoenix.LiveViewTest
  alias GearedCloud.{GitHubApp, GitHubInstallation, Organizations}

  defp organization(user, name) do
    {:ok, request} = GearedCloud.request(%{email: user.email, organization: name}, user)
    :ok = GearedCloud.decide(request.id, "approved", user)
    {:ok, slug} = Organizations.reserve(request)
    Geared.Repo.get_by!(GearedCloud.Organization, slug: slug)
  end

  setup %{conn: conn} do
    previous = Application.get_env(:geared, :github_app)
    defaults = Req.default_options()

    Application.put_env(:geared, :github_app,
      client_id: "test",
      client_secret: "test",
      slug: "test",
      private_key: "unused"
    )

    Req.default_options(plug: {Req.Test, GitHubApp})

    on_exit(fn ->
      Application.put_env(:geared, :github_app, previous)
      Req.default_options(defaults)
    end)

    user = user_fixture()
    org = organization(user, "First")
    conn = log_in_user(conn, user)
    assert post(conn, ~p"/github/install").status == 403
    opened = post(conn, ~p"/o/#{org.slug}/open")
    start = post(opened, ~p"/github/install")
    uri = URI.parse(redirected_to(start))
    assert uri.host == "github.com"
    %{"state" => state} = URI.decode_query(uri.query)

    %{
      start: start,
      params: %{state: state, code: "code", installation_id: "123"},
      user: user,
      org: org
    }
  end

  test "the connection belongs to the initiating organization and can be removed", %{
    start: start,
    params: params,
    org: org
  } do
    Req.Test.stub(GitHubApp, fn conn ->
      case conn.request_path do
        "/login/oauth/access_token" ->
          Req.Test.json(conn, %{access_token: "test"})

        "/user/installations" ->
          Req.Test.json(conn, %{
            installations: [
              %{id: 123, suspended_at: nil, account: %{id: 11, login: "owner", type: "User"}}
            ]
          })

        "/user" ->
          Req.Test.json(conn, %{id: 11})
      end
    end)

    done = get(start, ~p"/github/callback", params)
    assert redirected_to(done) == "/settings/integrations"
    refute get_session(done, :github_install)
    assert Geared.Repo.get_by!(GitHubInstallation, installation_id: 123).org_id == org.id
    {:ok, view, _} = live(done, ~p"/settings/integrations")
    assert has_element?(view, "#disconnect-github")
    Geared.Tenant.select(nil)
    removed = delete(done, ~p"/github/installation")
    assert redirected_to(removed) == "/settings/integrations"
    refute Geared.Repo.exists?(GitHubInstallation)
  end

  test "a wrong state or switched organization rejects the callback before GitHub receives the code",
       %{start: start, params: params, user: user} do
    Req.Test.stub(GitHubApp, fn _ -> flunk("Unexpected GitHub call") end)
    failed = get(start, ~p"/github/callback", %{params | state: "wrong"})
    refute get_session(failed, :github_install)
    other = organization(user, "Second")
    switched = post(start, ~p"/o/#{other.slug}/open")
    returned = get(switched, ~p"/github/callback", params)
    assert redirected_to(returned) == "/settings/integrations"
    refute Geared.Repo.exists?(GitHubInstallation)
  end

  test "organization setup separates repository access, sync and linked sessions", %{
    start: conn,
    org: org,
    user: user
  } do
    alias Geared.{Repo, Tenant}
    alias Geared.Outcomes.PullRequest
    alias GearedCloud.SyncHealth
    other = organization(user, "Unrelated")
    now = DateTime.utc_now(:second)

    pr = %PullRequest{
      url: "https://github.com/example/sample/pull/11",
      repo: "example/sample",
      number: 11,
      state: "open",
      synced_at: now,
      first_session_id: "linked"
    }

    Tenant.run(other.id, fn -> Repo.insert!(pr) end)
    Tenant.run(org.id, fn -> SyncHealth.track(fn -> %{errors: []} end) end)
    {:ok, empty, _} = live(conn, ~p"/setup/organization")
    assert has_element?(empty, "#organization-sync", "Last successful sync")
    refute has_element?(empty, "#linked-session")
  end

  test "the admin can page through accessible repositories and open the linked session", %{
    start: conn,
    org: org
  } do
    alias Geared.{Repo, Tenant}
    alias Geared.Outcomes.PullRequest
    now = DateTime.utc_now(:second)

    pr = %PullRequest{
      url: "https://github.com/example/sample/pull/11",
      repo: "example/sample",
      number: 11,
      state: "open",
      synced_at: now,
      first_session_id: "linked"
    }

    Repo.insert!(%GitHubInstallation{org_id: org.id, installation_id: 42, account: "example"})
    Tenant.run(org.id, fn -> Repo.insert!(pr) end)
    key = :public_key.generate_key({:rsa, 2048, 65537})
    pem = :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, key)])

    Application.put_env(
      :geared,
      :github_app,
      Keyword.put(Application.fetch_env!(:geared, :github_app), :private_key, pem)
    )

    Req.Test.set_req_test_to_shared()

    Req.Test.stub(GitHubApp, fn req ->
      case req.request_path do
        "/app/installations/42/access_tokens" ->
          Req.Test.json(req, %{token: "test", expires_at: DateTime.add(now, 3600)})

        "/installation/repositories" ->
          assert get_req_header(req, "authorization") == ["Bearer test"]
          page = URI.decode_query(req.query_string)["page"]

          Req.Test.json(req, %{
            total_count: 21,
            repositories: [%{id: 1, full_name: "example/page-#{page}"}]
          })
      end
    end)

    {:ok, view, _} = live(conn, ~p"/setup/organization")
    render_async(view)
    assert has_element?(view, "#linked-session[href='/sessions/linked']", "example/sample#11")
    assert has_element?(view, "#available-repositories li", "example/page-1")
    view |> element("#next-repos") |> render_click()
    render_async(view)
    assert has_element?(view, "#available-repositories li", "example/page-2")
    refute has_element?(view, "#available-repositories li", "example/page-1")
  end
end
