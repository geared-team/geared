defmodule Geared.OIDC do
  @moduledoc "Community sign-in through one administrator-configured OpenID Connect issuer."

  alias Geared.Accounts
  alias Geared.OIDC.HTTP
  alias Oidcc.{Authorization, ClientContext, ProviderConfiguration, Token}

  @request %{timeout: 5_000, http_adapter: {HTTP, %{}}}

  def config do
    issuer = System.get_env("GEARED_OIDC_ISSUER")
    client = System.get_env("GEARED_OIDC_CLIENT_ID")
    secret = System.get_env("GEARED_OIDC_CLIENT_SECRET")

    with false <- Application.fetch_env!(:geared, :cloud),
         true <- HTTP.https?(issuer),
         %URI{query: nil} <- URI.parse(issuer),
         true <- present?(client) and present?(secret),
         {:ok, subjects} when is_map(subjects) and map_size(subjects) > 0 <-
           JSON.decode(System.get_env("GEARED_OIDC_SUBJECTS", "")),
         true <- Enum.all?(subjects, fn {email, sub} -> present?(email) and present?(sub) end) do
      %{issuer: issuer, client: client, secret: secret, subjects: subjects}
    else
      _ -> nil
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  @doc false
  def provider?(provider, issuer) do
    endpoints = [provider.authorization_endpoint, provider.token_endpoint, provider.jwks_uri]
    methods = provider.code_challenge_methods_supported

    provider.issuer == issuer and Enum.all?(endpoints, &HTTP.https?/1) and
      is_list(methods) and "S256" in methods
  end

  def context(config) do
    opts = %{request_opts: @request}

    with {:ok, {provider, _}} <- ProviderConfiguration.load_configuration(config.issuer, opts),
         true <- provider?(provider, config.issuer),
         {:ok, {keys, _}} <- ProviderConfiguration.load_jwks(provider.jwks_uri, opts) do
      {:ok, ClientContext.from_manual(provider, keys, config.client, config.secret)}
    else
      _ -> :error
    end
  end

  def authorize(context, redirect_uri) do
    flow = %{
      issuer: context.provider_configuration.issuer,
      client: context.client_id,
      redirect_uri: redirect_uri,
      state: random(),
      nonce: random(),
      pkce_verifier: random()
    }

    opts =
      Map.merge(flow, %{scopes: ~w(openid email), require_pkce: true, request_opts: @request})

    with true <- HTTP.https?(redirect_uri),
         {:ok, url} <- Authorization.create_redirect_url(context, opts) do
      {:ok, IO.iodata_to_binary(url), flow}
    else
      _ -> :error
    end
  end

  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  def authenticate(config, flow, params) do
    with %{"code" => code, "state" => state} when is_binary(state) <- params,
         true <- present?(code) and not Map.has_key?(params, "error"),
         true <- Plug.Crypto.secure_compare(flow.state, state),
         true <- flow.issuer == config.issuer and flow.client == config.client,
         true <- Map.get(params, "iss", config.issuer) == config.issuer,
         {:ok, context} <- context(config),
         {:ok, %{id: %{claims: claims}}} <- Token.retrieve(code, context, token_options(flow)) do
      invited_user(config, claims)
    else
      _ -> :error
    end
  end

  @doc false
  def token_options(flow) do
    %{
      redirect_uri: flow.redirect_uri,
      nonce: flow.nonce,
      pkce_verifier: flow.pkce_verifier,
      require_pkce: true,
      trusted_audiences: [],
      request_opts: @request
    }
  end

  @doc false
  def invited_user(%{issuer: issuer, subjects: subjects}, claims) do
    with %{"iss" => ^issuer, "email_verified" => true, "email" => email, "sub" => sub}
         when is_binary(email) and is_binary(sub) <- claims,
         {:ok, ^sub} <- Map.fetch(subjects, email),
         %Accounts.User{email: ^email} = user <- Accounts.get_user_by_email(email) do
      {:ok, user}
    else
      _ -> :error
    end
  end
end
