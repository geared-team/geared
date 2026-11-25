# Geared

Geared is self-hosted analytics for people and teams that use coding agents. It receives the OpenTelemetry data that Claude Code and Codex export. It shows sessions, tokens, cost, output, edit decisions, active time, tool errors and permission prompts.

Geared measures teams, not people. The dashboard groups data by team, agent and session. It does not rank people. The stored rows keep the attributes that the agents send, including `user.email` and account IDs.

## Run Geared

### With Docker Compose

1. Set a secret: `export SECRET_KEY_BASE=$(openssl rand -base64 48)`.
2. Run `docker compose up`.
3. Open http://localhost:4000.

To import local transcripts in the container, remove the comment marks from the `volumes` lines in `docker-compose.yml`. The folders are mounted read-only.

The Dockerfile and the Compose file were not built in a container yet. The release that they run was built and tested on macOS.

### With Elixir

You need Elixir 1.18 or later and PostgreSQL.

1. Run `mix setup` to install dependencies and create the database.
2. Run `mix phx.server`.
3. Open http://localhost:4000.

Set `GEARED_TIMEZONE`, for example `America/Sao_Paulo`, to put the day and week buckets of the charts in your time zone. The default is UTC.

## Connect an agent

Open http://localhost:4000/setup. The page shows the configuration for each agent, with the URL of your server and an optional team name. It also shows when Geared received the last event from each agent.

Geared accepts OTLP over HTTP with protobuf or JSON, on `POST /v1/metrics` and `POST /v1/logs`. It also accepts bodies compressed with gzip. Agent hooks send JSON to `POST /v1/hooks`.

### Claude Code

To test with one session, set the variables only for that process:

```sh
CLAUDE_CODE_ENABLE_TELEMETRY=1 \
OTEL_METRICS_EXPORTER=otlp \
OTEL_LOGS_EXPORTER=otlp \
OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4000 \
OTEL_RESOURCE_ATTRIBUTES=team.name=platform \
claude
```

To send data from every session, add the same variables to the `env` block in `~/.claude/settings.json`. Also add the `hooks` block from the setup page, so Geared can link pull requests to sessions. For every machine in a company, put both blocks in `managed-settings.json`.

Claude Code exports metrics every 60 seconds and events every 5 seconds. Set `OTEL_METRIC_EXPORT_INTERVAL=10000` to get metrics every 10 seconds.

Set `OTEL_LOG_TOOL_DETAILS=1` to let the permission report show Bash commands and suggest rules such as `Bash(git status *)`. Geared keeps only the command and its subcommand, for example `git status`, and removes the full command.

### Codex

To test with one run:

```sh
OTEL_RESOURCE_ATTRIBUTES=team.name=platform codex \
  -c 'otel.exporter={otlp-http={endpoint="http://localhost:4000/v1/logs",protocol="binary"}}' \
  -c 'otel.metrics_exporter={otlp-http={endpoint="http://localhost:4000/v1/metrics",protocol="binary"}}'
```

To send data from every run, add an `[otel]` block to `~/.codex/config.toml`. The setup page shows the block.

Codex sends no cost data. Geared shows Codex tokens and leaves the cost empty.

### Variables that Geared uses

- `team.name` in `OTEL_RESOURCE_ATTRIBUTES` sets the team.
- Geared sums delta metrics only. Delta is the default of both agents. Do not set `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE=cumulative`.
- Geared does not need prompt text. Keep `OTEL_LOG_USER_PROMPTS` unset.

## Import local history

OpenTelemetry shows data only from the day you turn it on. Both agents also write transcripts on disk: `~/.claude/projects` and `~/.codex/sessions`. The import reads the last 30 days of these files.

- On the setup page, click "Import the last 30 days".
- Or run `mix geared.import [--days 30] [--team NAME]`.
- In a release, run `bin/geared rpc "Geared.Import.run()"` while the server runs.

Rules of the import:

- Geared keeps lengths, counts and command prefixes. It never keeps prompt text, file contents or tool output. The exceptions are the pull request URL in the output of `gh pr create` and the commit SHA in the output of `git commit`.
- Only records from the last 30 days (or `--days`) are kept, also from long sessions that started earlier.
- A session that has OpenTelemetry data is not imported. If you turn on telemetry in a long session that already runs, the import skips that whole session, so its earlier history is missing. Requests that arrive by both sources are stored once, because both carry the same request ID.
- A second import inserts nothing new. Files that did not change are not read again.
- Transcripts have no cost. Geared estimates the Claude Code cost from list prices and marks it as estimated. Change prices with `config :geared, :prices`.

## Pull request outcomes

The outcomes page shows what happened to the pull requests that agents opened: merged, closed or open, the time to merge, the cost and the code survival.

Geared links a session to a pull request in these ways:

- An agent hook. After each shell command, a PostToolUse hook in Claude Code or Codex sends the hook JSON to `POST /v1/hooks`, with the repository, `HEAD` and `OTEL_RESOURCE_ATTRIBUTES` in headers. Geared keeps the pull request URL from the output of `gh pr create`, and the commit SHA and repository after `git commit`. It drops the rest of the JSON, the command output included. The setup page shows the hook next to the OpenTelemetry settings.
- The sync asks GitHub which pull requests contain each agent commit. This finds pull requests that a person opened from agent commits, also after a squash merge.
- On one machine, the transcript import also finds the URL in the output of `gh pr create`.

Geared writes nothing into commits or repositories. A commit that a person rewrites before the push, for example with a rebase, loses its link.

Claude Code does not pass `OTEL_RESOURCE_ATTRIBUTES` to hooks. The team of a hook row then comes from the OpenTelemetry rows of the same session.

To read the pull requests from GitHub:

1. Set `GEARED_GITHUB_TOKEN` to a token that can read pull requests and contents. Without it, Geared uses `gh auth token` on the machine that runs Geared.
2. Click "Sync with GitHub" on the outcomes page, or run `mix geared.outcomes`.
3. In a release, run `bin/geared rpc "Geared.Outcomes.sync()"` while the server runs.

Rules of the metrics:

- Merge rate is merged pull requests divided by merged and closed pull requests. Open pull requests are not in the rate.
- The cost of a session is split evenly across the pull requests that it is linked to. Cost per merged pull request is an estimate.
- A merged pull request is not read again. A closed pull request is read again, because it can be reopened.
- Code survival is the share of added lines of merged pull requests that git blame still gives to the pull request in the default branch. The commits of the pull request and its merge commit count, so squash merges work. Rebase merges with more than one commit, moved lines and reformatted lines count as removed. Each sync checks a merged pull request at most once a day.

## What Geared stores

Geared removes these attributes before it stores anything: `prompt`, `prompt_text`, `response`, `output`, `arguments`, `tool_parameters` and `tool_input`. Change the list with `config :geared, :attribute_denylist`.

- `otlp_payloads`: every request body after the removal above. A parse error does not lose data, and new metrics can come from old payloads.
- `events`: one row for each log event, with a common `kind` for both agents: `request`, `tool_result`, `tool_decision`, `prompt`, `api_error`, `session_start`, `pull_request` (a link between a session and a pull request) and `commit` (a commit that an agent made).
- `pull_requests`: one row for each linked pull request, with the title, state, times, line counts and commit SHAs from GitHub.
- `metric_points`: one row for each metric data point, histograms included, with a common `measure`: `lines_added`, `lines_removed`, `commits`, `pull_requests`, `edits_accepted`, `edits_rejected`, `agent_seconds` and `human_seconds`.

The OTLP and hook endpoints have no authentication. Do not expose them to the internet. Geared does not redirect to HTTPS. Put TLS on a proxy in front of Geared.

## Pages

- **Dashboard (`/`):** sessions, tokens and cost by agent over time, compared with the previous period. Tokens by type, models, cost by team, edit decisions, tool errors, active time, sessions with the highest cost and recent sessions.
- **Session (`/sessions/:id`):** the timeline of one session with prompts, model requests, tool calls, decisions and errors, and a running cost.
- **Outcomes (`/outcomes`):** agent pull requests, merge rate, median time to merge, cost per merged pull request and code survival.
- **Permission prompts (`/permissions`):** the tools that people approve by hand, and allow rules that would remove those prompts. Geared never suggests a rule for all Bash commands.
- **Setup (`/setup`):** the agent configuration and the import.

## Metric labels

- Cost on a subscription plan is the API-equivalent price, not money spent.
- Imported Claude Code cost is estimated from list prices.
- Imported transcripts have no human or agent time for Claude Code and no edit decisions.
- The dashboard shows a change from the previous period only when the data covers the whole previous period.
- Lines of code are volume, not value.
- Edit accept rate is a signal of tool quality, not of productivity.
- Claude Code reports human and agent time. Codex reports agent turn time only.

## Prototype scripts

The `prototype/` folder has Python scripts that read local Claude Code transcripts in `~/.claude/projects`. They compute session time, human attention, skill context use and the outcomes of pull requests that agents opened. Run them with `uv run prototype/<script>.py`.
