import Config

# An env var, or nil when it is not set or empty. Docker Compose passes
# empty strings for variables that the shell does not set.
env = fn name ->
  case {System.get_env(name), System.get_env(name <> "_FILE")} do
    {value, _} when value not in [nil, ""] -> value
    {_, path} when path not in [nil, ""] -> path |> File.read!() |> String.trim_trailing()
    _ -> nil
  end
end

if Application.fetch_env!(:geared, :cloud) do
  config :geared, :posthog_token, env.("GEARED_POSTHOG_TOKEN")
  config :geared, :loops_webhook_secret, env.("GEARED_LOOPS_WEBHOOK_SECRET")

  staging_id = "client_01MAWC4HSERWQAE414K3CM0KDD"
  client_id = env.("GEARED_WORKOS_CLIENT_ID") || if(config_env() == :dev, do: staging_id)
  api_key = env.("GEARED_WORKOS_API_KEY")

  if config_env() == :prod and System.get_env("FLY_APP_NAME") == "geared" do
    production_id = "client_01MAWC4JJ37D24ZZ9WKZRW3DXB"

    unless client_id == production_id and is_binary(api_key) and
             Regex.match?(~r/\Ask_[a-zA-Z0-9_-]+\z/, api_key) and
             not String.starts_with?(api_key, "sk_test_") do
      raise "Configure the WorkOS Production client ID and API key for Geared on Fly."
    end
  end

  config :geared, workos_client_id: client_id, workos_api_key: api_key

  config :geared, :github_app,
    client_id: env.("GEARED_GITHUB_APP_CLIENT_ID"),
    client_secret: env.("GEARED_GITHUB_APP_CLIENT_SECRET"),
    private_key: env.("GEARED_GITHUB_APP_PRIVATE_KEY"),
    slug: env.("GEARED_GITHUB_APP_SLUG")
end

quota = String.to_integer(env.("GEARED_INGEST_REQUESTS_PER_MINUTE") || "6000")
if quota < 1, do: raise("GEARED_INGEST_REQUESTS_PER_MINUTE must be positive.")

config :geared,
  metrics_token: env.("GEARED_METRICS_TOKEN"),
  timezone: env.("GEARED_TIMEZONE"),
  instance_name: env.("GEARED_INSTANCE_NAME"),
  ingest_requests_per_minute: quota,
  secure_setup: config_env() == :prod

scheme = env.("PHX_URL_SCHEME") || if(env.("PHX_HOST"), do: "https", else: "http")
default_port = if scheme == "https", do: "443", else: env.("GEARED_PORT") || "4000"
port = String.to_integer(env.("PHX_URL_PORT") || default_port)

# Only an empty installation can create the first admin at startup.
if config_env() != :test do
  config :geared, :admin_email, env.("GEARED_ADMIN_EMAIL")
end

# The address that agents send to, when it differs from the address of the
# pages (for example ingest.example.com next to app.example.com). Without
# it, the setup page uses the address that the browser used.
ingest_url = env.("GEARED_INGEST_URL")
config :geared, :ingest_url, ingest_url

if host = env.("PHX_HOST") do
  ingest = URI.parse(ingest_url || "")
  ingest_host = if ingest.host, do: String.downcase(ingest.host)

  if scheme == "https" and ingest_url != nil and (ingest.scheme != "https" or is_nil(ingest_host)) do
    raise "Set GEARED_INGEST_URL to an HTTPS address."
  end

  config :geared,
    base_url: URI.to_string(%URI{host: host, scheme: scheme, port: port}),
    public_origin: [
      https: scheme == "https",
      ingest_host: if(ingest_host != String.downcase(host), do: ingest_host)
    ]
end

# GitHub access for pull request outcomes. The token needs read access to
# pull requests and contents.
if config_env() != :test do
  config :geared, :github, token: env.("GEARED_GITHUB_TOKEN")
end

# GitHub sync every hour, when a token is set. "off" turns it off. The
# "Sync with GitHub" button of the outcomes page still works.
if env.("GEARED_GITHUB_SYNC") == "off" do
  config :geared, Geared.Outcomes.Scheduler, enabled: false
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/geared start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :geared, GearedWeb.Endpoint, server: true
end

config :geared, GearedWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :geared, GearedWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/geared_web/router\.ex$"E,
        ~r"lib/geared_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  external_url = env.("DATABASE_URL")

  database_url =
    external_url ||
      if password = env.("GEARED_DB_PASSWORD") do
        user = env.("GEARED_DB_USER") || "geared"
        "ecto://#{URI.encode_www_form(user)}:#{URI.encode_www_form(password)}@db/geared"
      end ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  uri = URI.parse(database_url)

  {modes, other} =
    URI.query_decoder(uri.query || "")
    |> Enum.split_with(fn {key, _} -> String.starts_with?(key, "ssl") end)

  ca = if external_url, do: env.("GEARED_DATABASE_CA"), else: "/run/geared-trust/ca.crt"

  verify? =
    case {env.("GEARED_DATABASE_TLS"), modes} do
      {nil, []} ->
        ca != nil

      {"verify-full", []} ->
        true

      {nil, [{"ssl", "true"}]} ->
        true

      {nil, [{"sslmode", mode}]} when mode in ["require", "verify-ca", "verify-full"] ->
        true

      {nil, [{"ssl", "false"}]} when is_nil(ca) ->
        false

      {nil, [{"sslmode", "disable"}]} when is_nil(ca) ->
        false

      _ ->
        raise "Set GEARED_DATABASE_TLS=verify-full and remove SSL parameters from DATABASE_URL."
    end

  ssl =
    if verify? and ca != nil,
      do: [verify: :verify_peer, cacertfile: String.to_charlist(ca)],
      else: verify?

  query = if other != [], do: URI.encode_query(other, :rfc3986)

  config :geared, Geared.Repo,
    url: URI.to_string(%{uri | query: query}),
    ssl: ssl,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6,
    # A small managed database can take 40 s or more to open a new
    # connection, while open connections answer fast. The defaults (5 s and
    # 15 s) then fail every new connection, also the one of the release
    # migrations. The pool keeps a connection once it is open.
    connect_timeout: 60_000,
    handshake_timeout: 60_000

  # The key that signs the login cookies. SECRET_KEY_BASE wins. Without it,
  # Geared reads the key from GEARED_DATA_DIR, and makes a random key there
  # at the first start. The Docker image sets GEARED_DATA_DIR to a volume.
  secret_key_base =
    env.("SECRET_KEY_BASE") ||
      if dir = env.("GEARED_DATA_DIR") do
        path = Path.join(dir, "secret_key_base")

        # :exclusive fails when the file exists, so a second start keeps the key.
        if System.get_env("GEARED_BACKUP_ACTION") not in ["backup", "list"] and
             File.write(path, Base.encode64(:crypto.strong_rand_bytes(48)), [:write, :exclusive]) ==
               :ok,
           do: File.chmod!(path, 0o600)

        case File.read(path) do
          {:ok, key} -> key
          {:error, reason} -> raise "Cannot read #{path}: #{:file.format_error(reason)}"
        end
      else
        raise "Set SECRET_KEY_BASE (openssl rand -base64 48), or set GEARED_DATA_DIR to a folder that Geared can write."
      end

  host = env.("PHX_HOST") || "localhost"

  # The live socket accepts pages from PHX_HOST, with any scheme and port, so
  # a TLS proxy in front of Geared works. Without PHX_HOST, it accepts pages
  # from the host, scheme and port of the request, so Geared works by name and
  # by IP address. Both refuse pages of other sites.
  config :geared, GearedWeb.Endpoint,
    check_origin: if(env.("PHX_HOST"), do: ["//" <> host], else: :conn)

  config :geared, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # Saved SMTP settings still work when the default mailer is disabled.
  if smtp_host = env.("SMTP_HOST") do
    config :geared, Geared.Mailer,
      adapter: Swoosh.Adapters.SMTP,
      relay: smtp_host,
      port: String.to_integer(env.("SMTP_PORT") || "587"),
      username: env.("SMTP_USERNAME"),
      password: env.("SMTP_PASSWORD"),
      auth: :if_available,
      tls: :always,
      tls_options: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: String.to_charlist(smtp_host),
        depth: 99,
        # Accept a wildcard certificate, such as *.resend.com for
        # smtp.resend.com. Erlang checks host names without wildcards
        # unless it gets the HTTPS rules.
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
  else
    config :geared, Geared.Mailer, adapter: nil
  end

  # The sender of the login emails: an address, or a name and an address
  # as "Geared <login@example.com>".
  if from = env.("GEARED_MAIL_FROM") do
    mail_from =
      case Regex.run(~r/^\s*(.*?)\s*<([^<>\s]+)>\s*$/, from) do
        [_, name, address] -> {name, address}
        nil -> String.trim(from)
      end

    config :geared, :mail_from, mail_from
  end

  config :geared, GearedWeb.Endpoint,
    # The public URL in the login emails. Compose passes the host port in
    # GEARED_PORT.
    url: [
      host: host,
      port: port,
      scheme: scheme
    ],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :geared, GearedWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :geared, GearedWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
