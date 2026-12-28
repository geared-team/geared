defmodule GearedWeb.OIDCControllerTest do
  use GearedWeb.ConnCase, async: false

  import Geared.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Geared.OIDC

  @issuer "https://id.example.org"
  @redirect_uri "https://geared.example.org/users/oidc/callback"

  setup do
    settings = %{
      "GEARED_OIDC_ISSUER" => @issuer,
      "GEARED_OIDC_CLIENT_ID" => "geared",
      "GEARED_OIDC_CLIENT_SECRET" => "local-test",
      "GEARED_OIDC_SUBJECTS" => ~s({"person@example.org":"123"})
    }

    old = Map.new(settings, fn {key, _} -> {key, System.get_env(key)} end)

    on_exit(fn ->
      for {key, value} <- old do
        if value, do: System.put_env(key, value), else: System.delete_env(key)
      end
    end)

    System.put_env(settings)
  end

  test "the login page only offers configured Community sign-in", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/users/log-in")
    assert has_element?(view, "#login-oidc") == not Application.fetch_env!(:geared, :cloud)

    System.delete_env("GEARED_OIDC_CLIENT_SECRET")
    {:ok, view, _} = live(conn, ~p"/users/log-in")
    refute has_element?(view, "#login-oidc")
    assert has_element?(view, "#login_form_magic")

    unless Application.fetch_env!(:geared, :cloud) do
      assert post(conn, "/users/oidc").status == 404
      assert get(conn, "/users/oidc/callback").status == 404
    end
  end

  test "discovery requires the configured issuer, HTTPS endpoints and S256" do
    provider = %Oidcc.ProviderConfiguration{
      issuer: @issuer,
      authorization_endpoint: @issuer <> "/authorize",
      token_endpoint: @issuer <> "/token",
      jwks_uri: @issuer <> "/keys",
      code_challenge_methods_supported: ["S256"]
    }

    assert OIDC.provider?(provider, @issuer)
    refute OIDC.provider?(provider, @issuer <> "/tenant")

    for methods <- [:undefined, ["plain"]] do
      refute OIDC.provider?(%{provider | code_challenge_methods_supported: methods}, @issuer)
    end

    for endpoint <- [:authorization_endpoint, :token_endpoint, :jwks_uri] do
      refute OIDC.provider?(Map.put(provider, endpoint, "http://id.example.org"), @issuer)
    end
  end

  defp client do
    provider = %Oidcc.ProviderConfiguration{
      issuer: @issuer,
      authorization_endpoint: @issuer <> "/authorize",
      code_challenge_methods_supported: ["plain", "S256"],
      id_token_signing_alg_values_supported: ["ES256"]
    }

    key = JOSE.JWK.generate_key({:ec, "P-256"})

    context =
      Oidcc.ClientContext.from_manual(provider, JOSE.JWK.to_public(key), "geared", "secret")

    {key, context}
  end

  test "the provider receives the challenge and never receives the verifier in the browser" do
    {_, context} = client()
    assert {:ok, url, flow} = OIDC.authorize(context, @redirect_uri)
    params = URI.decode_query(URI.parse(url).query)
    assert params["response_type"] == "code"
    assert params["code_challenge_method"] == "S256"

    assert params["code_challenge"] ==
             Base.url_encode64(:crypto.hash(:sha256, flow.pkce_verifier), padding: false)

    refute url =~ flow.pkce_verifier
    assert params["nonce"] == flow.nonce
    assert params["state"] == flow.state
    assert {:ok, _, next} = OIDC.authorize(context, @redirect_uri)

    for key <- [:nonce, :state, :pkce_verifier],
        do: refute(Map.fetch!(next, key) == Map.fetch!(flow, key))
  end

  test "token validation binds the signed identity to the issuer, client and login nonce" do
    {key, context} = client()
    {:ok, _, flow} = OIDC.authorize(context, @redirect_uri)
    opts = OIDC.token_options(flow)
    now = System.system_time(:second)

    claims = %{
      "iss" => @issuer,
      "aud" => "geared",
      "sub" => "123",
      "nonce" => flow.nonce,
      "iat" => now,
      "exp" => now + 60
    }

    validate = fn fields ->
      {_, token} = key |> JOSE.JWT.sign(%{"alg" => "ES256"}, fields) |> JOSE.JWS.compact()
      Oidcc.Token.validate_id_token(token, context, opts)
    end

    assert {:ok, ^claims} = validate.(claims)

    for {name, value} <- [
          {"iss", @issuer <> "/other"},
          {"aud", "other"},
          {"nonce", "wrong"},
          {"exp", now - 60}
        ] do
      assert {:error, _} = validate.(Map.put(claims, name, value))
    end
  end

  test "only the configured issuer, subject and verified invited address select a local account" do
    user = unconfirmed_user_fixture()
    config = %{issuer: @issuer, subjects: %{user.email => "123", "absent@example.org" => "456"}}

    claims = %{
      "iss" => @issuer,
      "sub" => "123",
      "email_verified" => true,
      "email" => user.email,
      "role" => "admin"
    }

    assert {:ok, %{id: id, role: "member"}} = OIDC.invited_user(config, claims)
    assert id == user.id

    for changes <- [
          %{"iss" => @issuer <> "/other"},
          %{"sub" => "456"},
          %{"email_verified" => "true"},
          %{"email_verified" => false},
          %{"email" => "absent@example.org", "sub" => "456"}
        ] do
      assert :error = OIDC.invited_user(config, Map.merge(claims, changes))
    end

    refute Geared.Accounts.get_user_by_email("absent@example.org")
  end

  unless Application.compile_env(:geared, :cloud) do
    @tag :external
    test "the start route discovers an issuer and redirects without disclosing the verifier", %{
      conn: conn
    } do
      System.put_env("GEARED_OIDC_ISSUER", "https://accounts.google.com")
      previous = Application.get_env(:geared, :base_url)
      on_exit(fn -> Application.put_env(:geared, :base_url, previous) end)
      Application.put_env(:geared, :base_url, "https://geared.example.org")
      conn = post(conn, "/users/oidc")
      url = redirected_to(conn)
      assert URI.parse(url).host == "accounts.google.com"
      assert {:ok, flow} = Phoenix.Token.decrypt(@endpoint, "oidc", get_session(conn, :oidc))
      params = URI.decode_query(URI.parse(url).query)
      assert params["state"] == flow.state
      assert params["redirect_uri"] == @redirect_uri
      assert params["code_challenge_method"] == "S256"
      refute url =~ flow.pkce_verifier
    end

    test "the callback rejects missing, expired and mismatched sessions", %{conn: conn} do
      flow = %{state: "original", issuer: @issuer, client: "geared"}
      token = Phoenix.Token.encrypt(@endpoint, "oidc", flow)

      expired =
        Phoenix.Token.encrypt(@endpoint, "oidc", flow,
          signed_at: System.system_time(:second) - 301
        )

      for {session, params} <- [
            {token, %{"state" => "wrong"}},
            {token, %{"state" => "original", "iss" => "other"}},
            {expired, %{"state" => "original"}},
            {nil, %{"state" => "original"}}
          ] do
        result =
          conn
          |> init_test_session(oidc: session)
          |> get("/users/oidc/callback", Map.put(params, "code", "code"))

        assert redirected_to(result) == "/users/log-in"
        refute get_session(result, :oidc)
        refute get_session(result, :user_token)
      end
    end
  end
end
