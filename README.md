# Geared

Geared is self-hosted analytics for teams that use coding agents. It receives the OpenTelemetry data that Claude Code exports and shows sessions, cost, tokens, output, edit decisions, active time and tool errors per team.

Geared measures teams, not people. The dashboard groups data by team and by session. It does not show a per-person view. The stored rows keep the attributes that Claude Code sends, including `user.email` and account IDs.

## Run Geared

You need Elixir 1.18 or later and PostgreSQL.

1. Run `mix setup` to install dependencies and create the database.
2. Run `mix phx.server`.
3. Open http://localhost:4000.

## Point Claude Code at Geared

Geared receives OTLP over HTTP with JSON. Claude Code sends protobuf by default, so you must set the protocol.

To test with one session, set the variables only for that process:

```sh
CLAUDE_CODE_ENABLE_TELEMETRY=1 \
OTEL_METRICS_EXPORTER=otlp \
OTEL_LOGS_EXPORTER=otlp \
OTEL_EXPORTER_OTLP_PROTOCOL=http/json \
OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4000 \
OTEL_RESOURCE_ATTRIBUTES=team.name=platform \
claude
```

To send data from every session, add the same variables to the `env` block in `~/.claude/settings.json`:

```json
{
  "env": {
    "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
    "OTEL_METRICS_EXPORTER": "otlp",
    "OTEL_LOGS_EXPORTER": "otlp",
    "OTEL_EXPORTER_OTLP_PROTOCOL": "http/json",
    "OTEL_EXPORTER_OTLP_ENDPOINT": "http://localhost:4000",
    "OTEL_RESOURCE_ATTRIBUTES": "team.name=platform"
  }
}
```

Claude Code exports metrics every 60 seconds and events every 5 seconds. Data shows on the dashboard after the first metric export. Set `OTEL_METRIC_EXPORT_INTERVAL=10000` to get metrics every 10 seconds.

### Variables that Geared uses

- `team.name` in `OTEL_RESOURCE_ATTRIBUTES` sets the team. The dashboard filters and groups cost by this value.
- Geared sums delta metrics only. Delta is the Claude Code default. Do not set `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE=cumulative`. Geared stores cumulative payloads but does not show them.
- Geared does not need prompt text. Keep `OTEL_LOG_USER_PROMPTS` unset.

## What Geared stores

- `otlp_payloads`: every request body as received. Geared stores the body before it parses it. A parse error does not lose data, and new metrics can come from old payloads.
- `metric_points`: one row for each metric data point, with resource and point attributes merged.
- `events`: one row for each log event, such as `claude_code.api_request` or `claude_code.tool_result`.

The OTLP endpoints are `POST /v1/metrics` and `POST /v1/logs`. They have no authentication. Do not expose them to the internet.

## Dashboard

- Active sessions, cost, agent time per human hour, commits and pull requests.
- Tokens by type: input, output, cache read and cache creation.
- Cost by model and cost by team.
- Edit decisions: accepted, rejected and accept rate.
- Tool errors by tool, and API errors.
- Active time: human (`user`) and agent (`cli`).
- Recent sessions with cost, tokens, lines, commits and active time.

## Prototype scripts

The `prototype/` folder has Python scripts that read local Claude Code transcripts in `~/.claude/projects`. They compute session time, human attention, skill context use and the outcomes of pull requests that agents opened. Run them with `uv run prototype/<script>.py`.
