# Archived Geared product plan

This historical plan describes proposed features. See the [current editions](../editions.md) for available builds and the [access rules](../access.md) for roles.

This plan lists the features and charts for the next versions of Geared. It covers two audiences: single developers and enterprise teams. It also covers the integrations with Claude Code and Codex.

Each feature has a data tier:

- **T1:** the data is in `metric_points` or `events` today. The work is a query and a chart.
- **T2:** the data is in the stored rows, but Geared must derive it, for example session length from event times.
- **T3:** Geared must collect new data, for example pull request outcomes from GitHub.

## 1. Audiences

### Single developer

A developer runs Geared on a laptop and sees their own sessions. The viewer is the subject of the data, so a personal view is correct here. The main questions are:

- What did my agents cost this week, and which model used the money?
- How much agent work did I get for each hour of my attention?
- Which sessions went well, and which sessions wasted time or tokens?
- Which tools, plugins and MCP servers fail or slow me down?

A single developer does not want to wait weeks for data. Geared must show history on the first day (see section 4.3, transcript import).

### Enterprise team

A company runs one central Geared. Many developers send data to it. Managers, platform engineers and finance read it. The main questions are:

- **Adoption:** Who uses coding agents, how often, and is use growing?
- **Spend:** What do we spend, on which models, and do we stay in budget?
- **Outcomes:** Does agent work turn into merged code?
- **Friction:** Where do agents fail, and where do developers block on prompts?
- **Posture:** Which settings, plugins and MCP servers are in use, and are clients up to date?

### One product, two modes

Both audiences use the same code and the same data model. The mode changes the access rules, not the charts.

| | Personal mode | Team mode |
|---|---|---|
| Deployment | `mix phx.server` or one Docker container on localhost | Docker Compose or Kubernetes with Postgres |
| Login | None, localhost only | SSO (OIDC) |
| Who sees what | The owner sees everything | Roles: developer, team lead, admin (section 6) |
| Per-person data | Shown, because the viewer is the person | Hidden from managers. Each developer sees only their own personal view. |
| Ingest auth | Optional | Required token for each team |

## 2. Principles

1. **Coaching, not surveillance.** A lead sees the data of their teams, for a team of any size. Nobody sees a ranking of people. A developer always sees their own data and who can see it (`docs/archive/vision.md`, rule 8).
2. **Agent-neutral.** Claude Code and Codex data go into one model at the ingest boundary. Charts do not have branches for each agent.
3. **Trends first.** Every number shows its change compared to the previous period. Totals alone do not show if something improves.
4. **Honest labels.** Geared labels estimates as estimates. Lines of code are volume, not value.
5. **Raw first, scrubbed.** Geared keeps the received payload so it can derive new metrics later. It removes sensitive attributes before it stores anything (section 4.4).

## 3. What the agents send today

These facts come from real payloads: a Claude Code 2.x session and a Codex 0.171.0 `codex exec` run, both on 2026-11-25.

| Signal | Claude Code | Codex |
|---|---|---|
| Session key | `session.id` | `conversation.id` |
| Agent name | `service.name` = `claude-code` | `service.name` = `codex_exec` (CLI runs) |
| Cost | `claude_code.cost.usage` metric, `cost_usd` on `api_request` | No cost data with ChatGPT login. Geared must estimate it from tokens. |
| Tokens | `token.usage` metric by type, tokens on `api_request` | `codex.sse_event` with `event.kind` = `response.completed`: input, cached, cache write, output, reasoning tokens. Also the `codex.turn.token_usage` histogram. |
| Lines, commits, PRs | `lines_of_code.count`, `commit.count`, `pull_request.count` | Not sent. Needs the git integration (section 4.5). |
| Edit and tool decisions | `code_edit_tool.decision`, `tool_decision` with `source` | `codex.tool_decision` with `decision` (`approved`, `approved_for_session`, `denied`, `abort`) and `source` |
| Active time | `active_time.total` with `type` = `user` or `cli` | Not sent. Geared can derive agent time from `codex.turn.e2e_duration_ms` and turn events. |
| Tool results | `tool_result`: `tool_name`, `success`, `error_type`, `duration_ms` | `codex.tool_result`: `tool_name`, `success`, `duration_ms`, `mcp_server` |
| Latency | `duration_ms`, `ttft_ms` on `api_request` | `codex.turn_ttft`, `ttft_ms` on `sse_event`, `codex.turn.ttft.duration_ms` histogram |
| Configuration | `plugin_loaded`, `mcp_server_connection`, hook events, `permission_mode`, `effort` | `codex.conversation_starts`: `sandbox_policy`, `approval_policy`, `mcp_servers`, `reasoning_effort` |
| Prompts | `user_prompt` with `prompt_length`. The text is redacted by default. | `codex.user_prompt` with `prompt_length`. The text is redacted by default. |
| Client version | `service.version` | `app.version` |

Important findings:

- **Codex sends tool output in clear text.** `codex.tool_result` has `arguments` and `output` even when `otel.log_user_prompt = false`. These attributes contain commands, file paths and file contents.
- **Codex uses histograms.** 51 of the 81 Codex metrics in the probe were histograms. Geared drops histograms today, so it loses Codex token usage and turn durations.
- **Claude Code cost on a subscription is an estimate.** `anthropic.plan` tells the plan. On a subscription, `cost.usage` is the API-equivalent price, not money spent.
- **Both agents send personal identifiers:** `user.email`, account IDs and `host.name` (Codex).

## 4. Integrations

### 4.0 Collection strategy

Geared uses four sources. Each source has one job.

| Source | Job | Why this source |
|---|---|---|
| OpenTelemetry | Primary source for usage, cost, tokens, decisions and errors in both modes | Both vendors support it. IT can enforce it on every machine through managed settings. It sends data while the session runs. |
| Hooks | Link sessions to commits and repositories | OpenTelemetry does not send the repository, the branch or the commit. A hook can write a commit trailer. |
| Transcript import | History on the first day, and detail for personal mode | Local files have months of history and fields that OpenTelemetry does not send. |
| Vendor admin APIs | Check spend and seat use against the bill in team mode | The vendor records every request on the server, also from machines without the Geared configuration. |

OpenTelemetry has limits that a manager must know:

- It covers only machines that have the configuration. Managed settings fix this for company machines, not for personal machines or cloud sessions.
- The export is best effort. If Geared is down, the client drops the data after a short retry. Charts can have gaps.
- A developer can send wrong attribute values, for example a wrong `team.name`. Ingest tokens fix this (section 4.1).

The vendor admin APIs give the complete total. OpenTelemetry gives the detail. Geared shows the difference between the two as "coverage", so a manager can see how much use Geared does not see.

### 4.1 Claude Code

1. **Accept OTLP protobuf.** Claude Code sends `http/protobuf` by default. Today a user must set `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`, and a missed variable gives a silent 415. Geared will decode protobuf into the same map shape as the JSON body, so the parser keeps one path.
2. **Setup command.** `mix geared.setup claude` prints the `env` block for `~/.claude/settings.json`, with the server URL and token. For enterprise, it prints a `managed-settings.json` file that IT can deploy to every machine.
3. **Ingest token.** Claude Code sends `OTEL_EXPORTER_OTLP_HEADERS="Authorization=Bearer <token>"`. In team mode, the token sets the team. A developer cannot send data for another team by editing `team.name`.
4. **Commit trailer hook.** A Claude Code plugin with a hook adds `Agent-Session: <session id>` and `Agent: claude-code` trailers to commits that the agent makes. This trailer links sessions to commits and pull requests (section 4.5).

### 4.2 Codex

1. **Configuration.** Codex reads `[otel]` in `~/.codex/config.toml`. The probe used per-run overrides, and data arrived on the current routes:

   ```sh
   codex -c 'otel.exporter={otlp-http={endpoint="http://localhost:4000/v1/logs",protocol="json"}}' \
         -c 'otel.metrics_exporter={otlp-http={endpoint="http://localhost:4000/v1/metrics",protocol="json"}}'
   ```

   `mix geared.setup codex` will print the `[otel]` block.
2. **Normalize at ingest.** Geared adds an `agent` column and fills `session_id` from `session.id` or `conversation.id`. One mapping table converts source event names to common names: request, tool result, tool decision, prompt, session start. Dashboard queries read the common names only.
3. **Store histograms.** Geared stores the sum and count of each histogram point, with a `kind` column. This recovers Codex token usage and turn durations.
4. **Estimate cost.** A price table for each model, in a config file that the user can edit, gives an estimated cost from tokens. The dashboard marks these values as estimated.
5. **Commit trailers.** A git `prepare-commit-msg` hook adds the same trailers for Codex commits. The hook reads the session ID from an environment variable that Codex sets for tool commands, or from the newest rollout file.

### 4.3 Transcript import (both agents)

OpenTelemetry only shows data from the day a user turns it on. Both agents also write local transcripts: `~/.claude/projects/**/*.jsonl` and `~/.codex/sessions/**`. A `mix geared.import` task reads these files and creates the same rows. It gives a single developer months of history on the first day. It also adds data that OpenTelemetry does not send: the working directory and git branch of each session, subagent use, compaction and skill loads.

The former prototype scripts computed session time, human attention, skill context use and pull request outcomes from Claude Code transcripts. They identified the input fields. In team mode, the import is opt-in for each developer, because transcripts contain prompt text.

### 4.4 Privacy at ingest

1. **Attribute denylist.** Geared removes `output`, `arguments`, `prompt`, `prompt_text`, `response` and `tool_parameters` before it stores the payload or the rows. The denylist is configurable.
2. **Pseudonymous identity.** In team mode, Geared replaces `user.email` and account IDs with a keyed hash. Distinct-user counts still work. Nobody can read the email from the database.
3. **Retention.** Raw payloads stay 30 days by default. Rows and daily rollups stay 13 months by default.

### 4.5 Git and GitHub (both agents)

1. Geared reads commit trailers from a GitHub App webhook, or from a local `git log` scan in personal mode.
2. For each pull request that has agent commits, Geared stores the state, time to merge, review count and CI result.
3. This data gives the outcome charts in section 5.3 for both agents. Claude Code metrics count only the commits that the agent runs itself. The trailers also count commits that a person makes from agent work.

## 5. Dashboard features

Each line gives the question, the chart, the tier and the audience (P = personal, T = team).

### 5.1 Adoption

| Question | Chart | Tier | Audience |
|---|---|---|---|
| How many developers use agents each week? | Line of weekly active developers per team | T1 | T |
| Is use a habit or a trial? | Bar: developers active 1, 2, 3 or 4 of the last 4 weeks | T2 | T |
| Which agents do we use? | Stacked area of sessions per day by agent | T1 | P, T |
| When do people use agents? | Heatmap of day of week by hour | T2 | P, T |
| Are clients up to date? | Stacked bar of sessions by client version | T1 | T |

### 5.2 Spend and efficiency

| Question | Chart | Tier | Audience |
|---|---|---|---|
| What do we spend, and will we stay in budget? | Stacked area of cost by model, with a budget line and a month-end forecast | T1, T2 | P, T |
| What does one active developer cost? | Bar of cost per active developer per week, for each team | T2 | T |
| Does the prompt cache work? | Line of cache hit rate: cache read tokens divided by all input tokens | T1 | P, T |
| Which models and effort levels use the money? | 100% stacked bar of tokens by model and effort | T1 | P, T |
| What does one outcome cost? | Line of cost per commit and cost per merged pull request | T2, T3 | P, T |
| Which sessions cost the most? | Table of the top sessions by cost, with a link to the session timeline | T1 | P |

Feature: a monthly budget for each team, with an alert at 80% and 100% through email or a Slack webhook.

### 5.3 Output and outcomes

| Question | Chart | Tier | Audience |
|---|---|---|---|
| How much agent work lands in git? | Bars of commits and pull requests per week, with the agent share | T1, T3 | P, T |
| Do agent pull requests get merged? | Stacked bar: merged, closed without merge, open. Box plot of time to merge. | T3 | P, T |
| Does agent code stay? | Line of agent lines still present after 14 days | T3 | P, T |
| How much code changes? | Lines added and removed per week, labeled "volume" | T1 | P, T |

### 5.4 Friction and quality

| Question | Chart | Tier | Audience |
|---|---|---|---|
| Do developers accept agent edits? | Line of edit accept rate, and a table by language | T1 | P, T |
| Where do developers block on permission prompts? | Stacked bar of tool decisions by source: config, user, rejected | T1 | P, T |
| Which tools fail? | Bar of failure rate by tool and error type, with a trend line | T1 | P, T |
| Does the API fail? | Bar of API errors by status code, retries | T1 | P, T |
| Is the agent slow? | Lines of time to first token and request duration, p50 and p95, by model | T1 | P, T |
| Do MCP servers and hooks fail? | Table of connection failures and hook errors | T1 | P, T |

The permission chart lists the tools that users approve by hand most often. A developer can add these tools to the allowlist. This feature gives direct value to the single developer.

### 5.5 Autonomy and attention

| Question | Chart | Tier | Audience |
|---|---|---|---|
| How much agent work do we get for each human hour? | Line of agent time divided by human time | T1, T2 | P, T |
| How long are sessions, and how many turns do they have? | Histograms of session length and turns per session | T2 | P, T |
| How long do agents wait for a person? | Distribution of the time from the last agent event to the next prompt | T2 | P, T |
| Do developers run agents in parallel? | Line of concurrent sessions per active developer | T2 | P, T |

### 5.6 Tooling and posture (platform teams)

| Question | Chart | Tier | Audience |
|---|---|---|---|
| Which plugins, skills and MCP servers are in use? | Table with the session count for each | T1 | T |
| What do hooks cost in time? | Table of hook run time and error count | T1 | P, T |
| Which permission and sandbox settings do people use? | Stacked bar of `permission_mode`, `sandbox_policy` and `approval_policy` | T1 | T |

### 5.7 Session timeline (personal)

One page for one session. It shows prompts, model requests, tool calls, decisions and errors on a time axis, with the cost as a running total. The timeline uses event times only. It does not show prompt text unless the user turns on the transcript import. In team mode, only the owner of the session can open the session timeline.

### 5.8 Cross-cutting features

- Every stat shows the change compared to the previous period.
- Filters: time range, team, agent, model and repository.
- Every chart links to the filtered list of sessions.
- **Annotations.** A user marks a date, for example "new CLAUDE.md rolled out". Trend charts show the mark, so a team can see the effect of a change.
- **Weekly digest.** A short email or Slack message for each team with spend, adoption and outcomes.
- **Export.** CSV for each chart, and a read-only JSON API.

## 6. Team mode platform

- **Roles:**
  - Developer: their own personal view, and team aggregates.
  - Team lead: aggregates for their teams.
  - Admin: all teams, settings, tokens and budgets.
- **Team size.** A team view shows its numbers for teams of all sizes, also for a team of one person. The roles decide who sees which person.
- **Team membership.** Geared maps the pseudonymous user to a team from the ingest token, a CSV upload or SCIM. It does not depend on `team.name` from the client.
- **Scale.** Geared partitions `metric_points` and `events` by month. A background job builds daily rollups by team, agent and model. Dashboard queries read the rollups.
- **Deployment.** A Docker image and a Docker Compose file with Postgres. A Helm chart comes later.

## 7. Non-goals

- Rankings or leaderboards of people.
- Per-person tables or charts for managers.
- Storing prompt text, model responses or tool output from OpenTelemetry.
- A productivity score from lines of code.
- A general OpenTelemetry backend for traces.

## 8. Metric labels

The dashboard shows these labels next to the values:

- **Cost on a subscription plan:** "API-equivalent cost".
- **Codex cost:** "estimated from tokens".
- **Lines of code:** "volume".
- **Active time:** the definition is different for each agent. The tooltip gives the source.
- **Claude Code commit and pull request counts:** "commits made by the agent".

## 9. Phases

1. **Foundation (both audiences)**
   - Trend charts with period comparison.
   - `agent` column, Codex normalization and histogram storage.
   - Privacy denylist at ingest.
   - Protobuf support.
   - Setup commands and a Docker image.
   - Done when a Claude Code session with default protocol settings and a Codex session show on the same trend charts.
2. **Personal depth**
   - Transcript import for both agents.
   - Session timeline.
   - Permission prompt report and allowlist suggestions.
   - Done when a new user sees 30 days of history within 5 minutes of the first start.
3. **Team mode**
   - Ingest tokens, SSO and roles.
   - Pseudonymous identity, rollups, budgets and alerts.
   - Weekly digest.
   - Done when two teams send data with separate tokens and each lead sees only their team.
4. **Outcomes**
   - Commit trailer hooks for both agents.
   - GitHub App and pull request outcomes.
   - Cost per merged pull request.
   - Done when the dashboard shows the merge rate of agent pull requests for one real repository.

## 10. Open decisions

- Scrub raw payloads at ingest (recommended), or keep them complete with a short retention?
- For single developers: Docker only, or also a packaged release that runs without Elixir?
- For Codex on a ChatGPT login: show estimated API cost, or tokens only?
- The Community server uses [FSL 1.1](../../LICENSE).
