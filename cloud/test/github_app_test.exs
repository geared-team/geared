defmodule GearedCloud.GitHubAppTest do
  use ExUnit.Case, async: false

  alias GearedCloud.GitHubApp
  import Plug.Conn

  @config [
    client_id: "test-client",
    client_secret: "test-secret",
    slug: "test-app",
    private_key: "invalid"
  ]
  @installation %{
    id: 42,
    suspended_at: nil,
    account: %{id: 5, login: "sample", type: "Organization"}
  }
  @admin %{state: "active", role: "admin", organization: %{id: 5}}

  setup do
    previous = Application.fetch_env(:geared, :github_app)
    defaults = Req.default_options()
    Application.put_env(:geared, :github_app, @config)
    Req.default_options(plug: {Req.Test, GitHubApp})

    on_exit(fn ->
      Req.default_options(defaults)

      case previous do
        {:ok, config} -> Application.put_env(:geared, :github_app, config)
        :error -> Application.delete_env(:geared, :github_app)
      end
    end)
  end

  test "the installation URL preserves state and blank credentials disable setup" do
    assert GitHubApp.configured?()

    assert GitHubApp.install_url("a+b&c") ==
             "https://github.com/apps/test-app/installations/new?state=a%2Bb%26c"

    Application.put_env(:geared, :github_app, Keyword.put(@config, :client_secret, " "))
    refute GitHubApp.configured?()
    assert {:error, :not_configured} = GitHubApp.verify_installation("code", 42)
    assert {:error, :not_configured} = GitHubApp.installation_token(42)
  end

  test "checks both pages with the user token and accepts an active organization admin" do
    Req.Test.stub(GitHubApp, fn
      %{host: "github.com", method: "POST", request_path: "/login/oauth/access_token"} = conn ->
        {:ok, body, conn} = read_body(conn)

        assert URI.decode_query(body) == %{
                 "code" => "code",
                 "client_id" => "test-client",
                 "client_secret" => "test-secret",
                 "redirect_uri" => "https://app.geared.team/github/callback"
               }

        Req.Test.json(conn, %{access_token: "user-token"})

      %{host: "api.github.com", method: "GET"} = conn ->
        assert get_req_header(conn, "authorization") == ["Bearer user-token"]

        case {conn.request_path, URI.decode_query(conn.query_string)["page"]} do
          {"/user/installations", "1"} -> next(conn, %{installations: [%{@installation | id: 8}]})
          {"/user/installations", "2"} -> Req.Test.json(conn, %{installations: [@installation]})
          {"/user/memberships/orgs", "1"} -> next(conn, [%{@admin | organization: %{id: 6}}])
          {"/user/memberships/orgs", "2"} -> Req.Test.json(conn, [@admin])
        end
    end)

    assert GitHubApp.verify_installation("code", "42") == {:ok, "sample"}
  end

  defp next(conn, body) do
    conn
    |> put_resp_header(
      "link",
      ~s(<https://api.github.com#{conn.request_path}?page=2>; rel="next")
    )
    |> Req.Test.json(body)
  end

  test "denies missing and suspended installations before checking membership" do
    for installation <- [
          %{@installation | id: 43},
          %{@installation | suspended_at: "2026-01-01T00:00:00Z"}
        ] do
      stub_user(installation, %{})
      assert {:error, :forbidden} = GitHubApp.verify_installation("code", 42)
    end
  end

  test "requires an active admin role in the installation organization" do
    stub_user(@installation, %{
      "/user/memberships/orgs" => [
        %{@admin | role: "member"},
        %{@admin | state: "pending"},
        %{@admin | organization: %{id: 7}}
      ]
    })

    assert {:error, :forbidden} = GitHubApp.verify_installation("code", 42)
  end

  test "only the owner can connect a personal installation" do
    personal = put_in(@installation, [:account, :type], "User")
    stub_user(personal, %{"/user" => %{id: 6, login: "sample"}})
    assert {:error, :forbidden} = GitHubApp.verify_installation("code", 42)
    stub_user(personal, %{"/user" => %{id: 5}})
    assert {:ok, "sample"} = GitHubApp.verify_installation("code", 42)
  end

  defp stub_user(installation, responses) do
    Req.Test.stub(GitHubApp, fn conn ->
      body =
        case conn.request_path do
          "/login/oauth/access_token" -> %{access_token: "user-token"}
          "/user/installations" -> %{installations: [installation]}
          path -> Map.fetch!(responses, path)
        end

      Req.Test.json(conn, body)
    end)
  end

  test "rejects OAuth errors and malformed installation IDs" do
    Req.Test.stub(GitHubApp, &Req.Test.json(&1, %{error: "bad_verification_code"}))
    assert {:error, :invalid_code} = GitHubApp.verify_installation("bad", 42)
    assert {:error, :invalid_installation_id} = GitHubApp.installation_token("42/other")
    assert {:error, :invalid_private_key} = GitHubApp.installation_token(42)
  end

  test "returns safe errors for HTTP and transport failures" do
    Req.Test.stub(GitHubApp, fn conn ->
      conn |> put_status(403) |> Req.Test.json(%{message: "sensitive detail"})
    end)

    assert {:error, {:github, 403}} = GitHubApp.verify_installation("code", 42)

    Req.Test.stub(GitHubApp, &Req.Test.transport_error(&1, :timeout))
    assert {:error, :request_failed} = GitHubApp.verify_installation("code", 42)
  end

  test "signs the app JWT and returns the installation token with its UTC expiry" do
    key = :public_key.generate_key({:rsa, 2048, 65537})
    public = {:RSAPublicKey, elem(key, 2), elem(key, 3)}
    pem = :public_key.pem_encode([:public_key.pem_entry_encode(:RSAPrivateKey, key)])
    Application.put_env(:geared, :github_app, Keyword.put(@config, :private_key, pem))

    Req.Test.stub(GitHubApp, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/app/installations/42/access_tokens"
      ["Bearer " <> jwt] = get_req_header(conn, "authorization")
      [header, claims, signature] = String.split(jwt, ".")

      assert :public_key.verify(
               header <> "." <> claims,
               :sha256,
               Base.url_decode64!(signature, padding: false),
               public
             )

      assert %{"alg" => "RS256"} = JSON.decode!(Base.url_decode64!(header, padding: false))

      assert %{"iss" => "test-client", "iat" => issued, "exp" => expiry} =
               JSON.decode!(Base.url_decode64!(claims, padding: false))

      assert_in_delta issued, System.system_time(:second) - 60, 2
      assert expiry - issued == 600

      conn
      |> put_status(201)
      |> Req.Test.json(%{token: "installation-token", expires_at: "2030-01-01T12:00:00Z"})
    end)

    assert {:ok, "installation-token", ~U[2030-01-01 12:00:00Z]} =
             GitHubApp.installation_token(42)
  end
end
