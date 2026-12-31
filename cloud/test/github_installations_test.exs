defmodule GearedCloud.GitHubInstallationsTest do
  use Geared.DataCase, async: false
  alias Geared.Accounts.{Scope, User}
  alias Geared.{Integrations, Tenant}
  alias GearedCloud.{GitHubInstallations, Organization, Organizations, Storage}

  defp organization(name) do
    owner = %{email: "#{name}@example.invalid"}
    {:ok, request} = GearedCloud.request(Map.put(owner, :organization, name), owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = Organizations.reserve(request)
    org = Repo.get_by!(Organization, slug: slug)
    user = Repo.one!(User, prefix: Storage.prefix(org.id))
    {org, Scope.for_user(user)}
  end

  test "an installation belongs to one organization until its admin disconnects it" do
    {first, admin} = organization("first")
    {second, other} = organization("second")
    assert admin.user.id == other.user.id
    assert {:error, :forbidden} = GitHubInstallations.connect(admin, 42, "team")
    assert :not_installed = GitHubInstallations.token()

    Tenant.run(first.id, fn ->
      assert {:error, :forbidden} = GitHubInstallations.connect(other, 42, "team")
      assert {:error, :forbidden} = GitHubInstallations.connect(Scope.open(), 42, "team")
      assert {:error, :invalid} = GitHubInstallations.connect(admin, 0, "team")
      assert :ok = GitHubInstallations.connect(admin, 42, "team")
      assert {:error, :already_connected} = GitHubInstallations.connect(admin, 43, "new")
      assert GitHubInstallations.current() == %{installation_id: 42, account: "team"}
      assert Repo.one!(User).email == admin.user.email
    end)

    Tenant.run(second.id, fn ->
      assert {:error, :already_connected} = GitHubInstallations.connect(other, 42, "team")
      assert is_nil(GitHubInstallations.current())
    end)

    assert :ok = Tenant.run(first.id, fn -> GitHubInstallations.disconnect(admin) end)
    assert :ok = Tenant.run(second.id, fn -> GitHubInstallations.connect(other, 42, "team") end)
  end

  test "moving an installation invalidates pending repository reads and cached tokens" do
    {first, admin} = organization("first")
    {second, other} = organization("second")
    stub_github()

    pending =
      Tenant.run(first.id, fn ->
        assert :ok = GitHubInstallations.connect(admin, 42, "team")
        expect_token("first-token", 3600)
        assert {:ok, "first-token"} = GitHubInstallations.token()
        GitHubInstallations.repository_task(GitHubInstallations.current(), 1)
      end)

    assert :ok = Tenant.run(first.id, fn -> GitHubInstallations.disconnect(admin) end)
    assert :ok = Tenant.run(second.id, fn -> GitHubInstallations.connect(other, 42, "team") end)

    Req.Test.stub(__MODULE__, fn _ -> flunk("The former organization contacted GitHub") end)

    assert :not_installed = Tenant.run(first.id, &GitHubInstallations.token/0)
    assert :error = pending |> Task.async() |> Task.await()

    expect_token("second-token", 3600)
    assert {:ok, "second-token"} = Tenant.run(second.id, &GitHubInstallations.token/0)
  end

  test "a stale scope cannot change the connection after local access changes" do
    {org, admin} = organization("stale")

    Tenant.run(org.id, fn ->
      user = Repo.one!(User)
      Repo.update!(change(user, confirmed_at: nil))
      assert {:error, :forbidden} = GitHubInstallations.connect(admin, 42, "team")
      Repo.update!(User.confirm_changeset(Repo.one!(User)))
      assert :ok = GitHubInstallations.connect(admin, 42, "team")
      Repo.update!(User.role_changeset(user, "member"))
      assert {:error, :forbidden} = GitHubInstallations.disconnect(admin)
      assert %{installation_id: 42} = GitHubInstallations.current()
    end)
  end

  test "each token lookup checks the binding and fails closed on suspension or GitHub errors" do
    {org, admin} = organization("tokens")
    stub_github()

    Tenant.run(org.id, fn ->
      refute Integrations.github_configured?()
      assert :ok = GitHubInstallations.connect(admin, 42, "team")
      assert Integrations.github_configured?()
      Req.Test.expect(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 403, "") end)
      assert %{errors: [{:github, :no_token}]} = Geared.Outcomes.sync()
      assert GearedCloud.SyncHealth.current().outcome == :failed
      assert :ok = GitHubInstallations.disconnect(admin)
      refute Integrations.github_configured?()

      assert {:ok, _} = Integrations.save(admin.user, :github, %{"token" => "saved"})
      assert Integrations.github_token() == "saved"
      assert :ok = GitHubInstallations.connect(admin, 42, "team")
      expect_token("app", 3600)
      assert Integrations.github_token() == "app"
      assert Integrations.github_token() == "app"
      assert :ok = GitHubInstallations.disconnect(admin)
      assert Integrations.github_token() == "saved"
      assert :ok = GitHubInstallations.connect(admin, 42, "team")
      expect_token("expired", -1)
      assert is_nil(Integrations.github_token())
      Req.Test.expect(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 403, "") end)
      assert is_nil(Integrations.github_token())
      expect_token("short", 30)
      assert Integrations.github_token() == "short"
      expect_token("fresh", 3600)
      assert Integrations.github_token() == "fresh"

      Tenant.run(nil, fn -> Repo.update!(change(org, suspended_at: DateTime.utc_now(:second))) end)

      assert is_nil(GitHubInstallations.current())
      assert is_nil(Integrations.github_token())
      assert {:error, :forbidden} = GitHubInstallations.disconnect(admin)
    end)
  end

  defp stub_github do
    previous = Application.fetch_env(:geared, :github_app)
    defaults = Req.default_options()

    on_exit(fn ->
      Req.default_options(defaults)

      case previous do
        :error -> Application.delete_env(:geared, :github_app)
        {:ok, config} -> Application.put_env(:geared, :github_app, config)
      end
    end)

    Req.default_options(plug: {Req.Test, __MODULE__})
    key = :public_key.generate_key({:rsa, 2048, 65537})
    pem = :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, key)])

    Application.put_env(:geared, :github_app,
      client_id: "test",
      client_secret: "fake",
      slug: "test",
      private_key: pem
    )
  end

  defp expect_token(token, seconds) do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/app/installations/42/access_tokens"
      expiry = DateTime.add(DateTime.utc_now(), seconds)
      Req.Test.json(conn, %{token: token, expires_at: DateTime.to_iso8601(expiry)})
    end)
  end
end
