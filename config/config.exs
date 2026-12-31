# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :geared,
  cloud: Mix.Project.config()[:geared_cloud],
  ecto_repos: [Geared.Repo],
  generators: [timestamp_type: :utc_datetime],
  # A share of interaction classes needs at least this many human turns.
  min_turns: 50

# The pages group and sort many rows. With the default work_mem of 4 MB,
# Postgres writes those sorts to disk. At 200 people and 30 days, 64 MB made
# the home page about 30% faster (docs/research/rollups.md).
#
# Unnamed statements: Postgres plans each query with its parameters. A named
# statement gets a generic plan after 5 runs, and that plan assumes that a
# list of session IDs has about 10 items: it reads 60,000 sessions one at a
# time and searches the list for each row (docs/research/rollups.md, section 10).
config :geared, Geared.Repo, parameters: [work_mem: "64MB"], prepare: :unnamed

# Registration locks the version table while it copies a tenant schema.
if Mix.Project.config()[:geared_cloud] do
  config :geared, Geared.Repo, migration_lock: :pg_advisory_lock
end

# Configure the endpoint
config :geared, GearedWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: GearedWeb.ErrorHTML, json: GearedWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Geared.PubSub,
  live_view: [signing_salt: "6uDVYlGW"]

# The login emails. Dev keeps them in memory and shows them on
# /dev/mailbox. config/runtime.exs sets SMTP for production.
config :geared, Geared.Mailer, adapter: Swoosh.Adapters.Local
config :geared, :mail_from, {"Geared", "geared@localhost"}
config :swoosh, :api_client, false

# A value from fewer base events gets a "low confidence" label, and its
# change from the previous period is "within noise". Raise the version
# when a value changes, so a reader can tell the rules apart.
config :geared, :low_confidence, version: 1, events: 10, human_hours: 10

# The adoption stages of a person (`Geared.Analytics.Stages`): the fewest
# active days of each stage in a window of `window_days` counted days.
# Raise the version when a value changes.
config :geared, :adoption_stages,
  version: 1,
  window_days: 28,
  stages: [daily: 16, regular: 8, occasional: 2, tried: 1]

# A change gives an effect and a verdict only when this percent of the
# active people of its teams used what it rolls out in the after window
# (`Geared.Annotations.Reach`). Raise the version when the value changes.
config :geared, :reach_gate, version: 1, percent: 50

# A spike alert (`Geared.Notify`) needs a day far above normal, by the rule
# of the usage chart (`Geared.Analytics.Burn.spike/2`), and at least
# `min_usd` of spend that day. Raise the version when a value changes.
config :geared, :spike_alert, version: 1, min_usd: 50.0

# A tool failure alert (`Geared.Analytics.Alerts`) compares the failure
# rate of each tool of a team in the last `window_hours` with the
# `baseline_days` before. It needs `min_calls` calls in both windows,
# `min_failures` failures in the window and a rise of at least
# `min_points` percentage points. Raise the version when a value changes.
config :geared, :tool_failure_alert,
  version: 1,
  window_hours: 24,
  baseline_days: 7,
  min_calls: 20,
  min_failures: 5,
  min_points: 10

# A silence alert (`Geared.Analytics.Alerts`): an agent and source
# (OpenTelemetry or the hook) of a team sent `min_events` events or more
# in the `baseline_days` before the last `silent_hours`, and nothing in the
# last `silent_hours`. 96 hours is longer than a long weekend. Raise the
# version when a value changes.
config :geared, :silence_alert, version: 1, silent_hours: 96, baseline_days: 7, min_events: 50

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  geared: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  geared: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use the built-in JSON module for JSON parsing in Phoenix
config :phoenix, :json_library, JSON

# List prices in USD per million tokens, {input, cached input, output}, for
# agents that send tokens but no cost (Codex, Gemini CLI, Cursor). OpenAI
# prices from https://developers.openai.com/api/docs/pricing, read on
# 2026-12-30. Cache writes use the 30-minute rate when duration is unknown.
#
# A price change takes a list in date order, so older usage keeps the older
# price: "gpt-x" => [{nil, {2.0, 0.2, 10.0}}, {~D[2027-01-01], {1.5, 0.15, 8.0}}].
# Each price applies from its UTC date (nil for the start) until the next.
# A new or corrected price reprices the stored usage on the next start
# (`Geared.Rollups.reprice/0`).
config :geared, :model_prices, %{
  # https://developers.openai.com/api/docs/models/gpt-6.3-astra
  # Standard short-context rates with 30-minute cache writes, verified on 2026-12-22.
  "gpt-6.3-astra" => {8.0, 0.4, 40.0, 10.0},
  "gpt-6.2-sol" => {2.0, 0.1, 10.0, 2.5},
  "gpt-6.2-astra" => {8.0, 0.4, 40.0, 10.0},
  "gpt-6.1-sol" => {2.0, 0.1, 10.0, 2.5},
  "gpt-6.1-terra" => {1.0, 0.05, 5.0, 1.25},
  "gpt-6-astra" => {10.0, 1.0, 50.0, 12.5},
  "gpt-6-sol" => {2.0, 0.2, 10.0, 2.5},
  "gpt-6-luna" => {0.1, 0.01, 0.5, 0.125},
  "gpt-5.6-sol" => {4.0, 0.4, 20.0, 5.0},
  "gpt-5.6-terra" => {2.0, 0.2, 12.0, 2.5},
  "gpt-5.6-luna" => {0.2, 0.02, 1.2, 0.25},
  "gpt-5.5" => {5.0, 0.5, 30.0},
  "gpt-5.3-codex" => {1.75, 0.175, 14.0},
  # https://platform.claude.com/docs/en/about-claude/pricing
  # The base write rate covers five minutes. Prices adjusts one-hour writes.
  "claude-opus-5-6" => {4.0, 0.2, 20.0, 5.0},
  "claude-sonnet-5-6" => {2.0, 0.1, 10.0, 2.5},
  "claude-mythos-5-2" => {8.0, 0.2, 40.0, 10.0},
  "claude-fable-5-2" => {8.0, 0.2, 40.0, 10.0},
  "claude-fable-5-1" => {10.0, 0.25, 50.0, 12.5},
  "claude-opus-5-5" => {4.0, 0.2, 20.0, 5.0},
  "claude-opus-5" => {5.0, 0.5, 25.0, 6.25},
  "claude-sonnet-5-5" => {2.0, 0.1, 10.0, 2.5},
  "claude-sonnet-5" => {2.0, 0.2, 10.0, 2.5},
  "claude-haiku-5-5" => {0.1, 0.01, 0.5, 0.125},
  # Google list prices, Standard tier, from https://aistudio.google.com/docs/pricing,
  # read on 2026-12-02. Output includes thinking tokens. Caching is implicit,
  # with no cache write price. Gemini 3.1 Pro Preview uses its price for
  # prompts up to 200K tokens.
  "gemini-4-carbon" => {4.0, 0.2, 20.0},
  "gemini-4-argon" => {4.0, 0.2, 20.0},
  "gemini-4-neon" => {3.0, 0.15, 15.0},
  "gemini-4-hydrogen" => {1.5, 0.075, 7.5},
  "gemini-3.8-flash" => [{nil, {0.75, 0.075, 3.75}}, {~D[2027-01-01], {1.5, 0.15, 7.5}}],
  "gemini-3.6-flash" => [{nil, {0.75, 0.075, 3.75}}, {~D[2027-01-01], {1.5, 0.15, 7.5}}],
  "gemini-3.5-flash-lite" => {0.3, 0.03, 2.5},
  "gemini-3.1-pro-preview" => {2.0, 0.2, 12.0},
  "gemini-3.1-flash-lite" => {0.25, 0.025, 1.5}
}

# The cheaper model of the same vendor that could do small work, for the
# model choice savings on the context page. A model without an entry has
# no cheaper alternative.
config :geared, :cheaper_models, %{
  "claude-fable-5-2" => "claude-opus-5-5",
  "claude-fable-5-1" => "claude-opus-5",
  "claude-opus-5-5" => "claude-sonnet-5-5",
  "claude-opus-5" => "claude-sonnet-5",
  "gpt-6.2-astra" => "gpt-6.2-sol",
  "gpt-6-astra" => "gpt-6-sol",
  "gpt-5.6-sol" => "gpt-5.6-terra"
}

# Hook calls carry the command and its output. Keep them out of the logs.
config :phoenix, :filter_parameters, [
  "code",
  "state",
  "password",
  "token",
  "secret",
  "webhook",
  "tool_input",
  "tool_response"
]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
