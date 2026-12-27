import Config

edition = if Mix.Project.config()[:geared_cloud], do: "_cloud", else: ""

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
#
# Each checkout, such as a git worktree, has its own test database. All
# connections to one database share the rollup lock and the unique indexes,
# so two test runs on one database can make each other fail.
config :geared, Geared.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database:
    "geared_test#{edition}_#{:erlang.phash2(Path.expand("..", __DIR__))}#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # Async LiveView tests share one PubSub topic, so a page can reload while
  # its test holds the sandbox connection.
  queue_target: 5_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :geared, GearedWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "BiE+L9uNuvF73UBtHt/Ihhzwjqy4Xn3Uf/uTFd6irQms44a5mIw8jrSgHeoKg3W3",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# The token only makes Geared act as if GitHub is set up. No test calls
# GitHub, except the tests tagged :external, which remove the token.
config :geared, :github, token: "test-token"

# The scheduler does not run in tests, so no message goes to Slack. Only the
# tests tagged :external send to Slack.
config :geared, Geared.Notify.Scheduler, enabled: false

# Async tests share one PubSub topic, so a message about new data from one
# test would reload the open pages of the others. A test that checks the
# reload sends the message to its own page.
config :geared, :broadcast, false

# Retention deletes rows only when a test calls it.
config :geared, Geared.Retention, enabled: false

config :geared, Geared.Mailer, adapter: Swoosh.Adapters.Test

# Pages give the same result without the rollup job. Tests call
# Geared.Rollups.run/0 when they need stored rollup rows.
config :geared, Geared.Rollups.Worker, enabled: false
config :geared, :boot_steps, false
config :geared, Geared.Ingest.Buffer, enabled: false

# The scheduled GitHub sync does not run in tests, so no test calls GitHub.
config :geared, Geared.Outcomes.Scheduler, enabled: false
