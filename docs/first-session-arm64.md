# First sessions on Linux ARM64 with Geared v0.2.0

On 2026-12-29, all five synthetic first sessions appeared in Setup and opened from Sessions. Four had a price. Cursor hooks supplied no usage or cost. The Spend chart showed $0.00 for Cursor despite the missing price.

This run covers the Linux ARM64 server and client for [issue #3](https://github.com/geared-team/geared/issues/3). It tests the real Geared CLI, the published server and synthetic agent inputs. No provider account or live model supplied data.

## Installation and isolation

- I used the [v0.2.0 release](https://github.com/geared-team/geared/releases/tag/v0.2.0) with PostgreSQL 17 and Docker Compose v2.23.0-desktop.1. The checksums for `compose.yaml`, `postgres-tls.sh` and `client.json` matched `SHA256SUMS`.
- The release pinned `ghcr.io/geared-team/geared@sha256:6d3670115d072d406524e0f44b43b650f39f3f92e054b72030fb7377f959f7f7`. Docker reported `linux/arm64`. The running container reported `Linux aarch64`.
- I used project `firstbkhhex`, new volumes and an internal Docker network. Docker did not publish the port on this network. A temporary relay connected `127.0.0.1:48763` to container loopback port 4000 through `docker exec`.
- I followed the [quickstart](quickstart.md) with `docker compose up -d --wait`, `bin/geared-server doctor --json` and `bin/setup`. The server reported `ready: true`. I created a synthetic administrator, saved UTC with no retention limit and made a personal token in Setup.
- I used the bundled Linux ARM64 CLI `0.6.3+bc243075642e` in a temporary home inside the container. Its SHA-256 matched the release manifest. I created the Claude Code and Codex directories before installation.
- I ran `geared install --server http://127.0.0.1:4000 --token-stdin` and used the generated hooks. I also ran the [bundled installer](agents.md#install-and-update-the-client) with the hidden token prompt in a second clean home. Both installations passed all seven `geared doctor` checks.

## First receipts and session links

Before ingestion, Setup showed “nothing yet” in all ten channel cells. System health showed no payload, hook or CLI installation. I sent one session at a time. After each first hook, I checked the agent row and latest session link at `/setup`. I also checked the last device hook at `/settings/system`. Both pages returned HTTP 200 with the administrator session.

System health shows the latest receipt across agents. The times below come from that page immediately after each first hook. Setup identified the agent. Times use UTC.

| Agent | First device hook | Setup link | OpenTelemetry in first run | Session tokens | Session cost |
| --- | --- | --- | --- | ---: | --- |
| Claude Code | 13:20:44 | `/sessions/arm-claude` | Logs and metrics | 11,000 | $0.12 supplied |
| Codex | 13:20:53 | `/sessions/arm-codex` | Logs and metrics | 22,000 | $0.16 estimated |
| Gemini CLI | 13:20:57 | `/sessions/arm-gemini` | Logs | 33,000 | $0.18 estimated |
| Cursor | 13:21:00 | `/sessions/arm-cursor` | Absent with hooks alone | Unknown | Unpriced |
| OpenCode | 13:21:24 | `/sessions/arm-opencode` | Unsupported by the plugin | 44,000 | $0.24 supplied |

I opened all five links from `/sessions` with the default `?range=30d` filter. Each returned HTTP 200. The initial HTML showed a loading message. I waited for the authenticated LiveView connection in a temporary browser profile. Each timeline showed a turn start and end. The four priced sessions each showed one model request.

## Inputs and cross-checks

I passed synthetic JSON to the configured hook commands through standard input. I used the settings from `/setup/more` for Gemini CLI and Cursor. I changed the server port to 4000 inside the container. I sent OpenTelemetry Protocol (OTLP) fixtures directly to `/v1/logs` and `/v1/metrics`. All five initial OTLP requests returned HTTP 200.

| Agent | Hook or plugin inputs | Usage fixture |
| --- | --- | --- |
| Claude Code | `SessionStart`, `UserPromptSubmit`, `Stop`, `SessionEnd` | Protobuf `claude_code.api_request` for `claude-sonnet-5` with 10,000 input and 1,000 output tokens. The delta metric repeated the 10,000 input tokens. |
| Codex | Same four hook events as Claude Code | Protobuf `codex.sse_event` with `response.completed` for `gpt-5.5` and 20,000 input and 2,000 output tokens. The turn metric supplied 1,200 ms. |
| Gemini CLI | `SessionStart`, `BeforeAgent`, `AfterAgent`, `SessionEnd` | JSON `gemini_cli.api_response` for `gemini-4-carbon` with 30,000 input, 2,800 output and 200 thinking tokens. The timeline showed 3,000 output tokens. |
| Cursor | `sessionStart`, `beforeSubmitPrompt`, `stop`, `sessionEnd` | No usage fixture in the first run. |
| OpenCode | The 2.x plugin received `prompt`, `session.step.ended` and `session.idle`. | The step supplied `claude-sonnet-5`, 40,000 input tokens, 4,000 output tokens and $0.24. |

I ran the Setup TypeScript plugin under Node.js on the host. A wrapper forwarded its `geared` arguments and standard input to the Linux CLI. Database rows confirmed 19 hook events, 3 OTLP request events and 2 metric points in the first run. The server stored the Codex duration as 1.2 seconds.

## Charts and missing signals

- Home showed $0.70 for the week ending December 29. Spend showed 4 of 5 sessions with a price and $0.34 in estimates. The daily chart and its table agreed with the four prices above. I checked each agent filter.
- Cursor showed “not priced” on the session page. The page also showed 0 requests and 0 tokens. The combined daily chart and table showed $0.00. The Cursor filter showed $0.00, 0 of 1 sessions with a cost and “No spend in this range.” These values do not establish zero usage or zero cost.
- Data health showed hook coverage for all five agents. It showed OpenTelemetry for Claude Code, Codex and Gemini CLI. It flagged Cursor as missing and excluded OpenCode from that check. Setup showed “nothing yet” for both empty OpenTelemetry cells.

## Separate follow-up checks

1. I created an organization token under Admin > Rollout. I posted a synthetic Cursor Enterprise `api_request` with the same conversation ID and email. The JSON log returned HTTP 200. Setup showed both channels. The existing session gained one `gpt-5.5` request, 55,000 tokens and an estimated $0.40. Spend rose to $1.10. Data health showed full coverage for the applicable channels.
2. I invoked the OpenCode 1.x plugin with `chat.message`, a `step-finish` part in `message.part.updated` and `session.idle`. A sixth session at `/sessions/arm-opencode1` showed 44,000 tokens and $0.24. The model name was absent. Sessions then showed $1.34.

The final server check reported ready, one current reporting device and no pending analytics. System health showed zero sessions and zero hour changes in the rollup queue. Its last device report showed one pending event before delivery. After delivery, `geared status` showed zero queued, failed or delayed events.

I removed the containers, network, volumes, local relays and temporary files. I verified that no project resources or listener remained.

## Coverage limits

I did not run provider applications, trust hooks in Codex, restart agents or verify live exporters. The Cursor Enterprise check used a fixture. The OpenCode checks invoked plugin callbacks directly. I did not test Linux AMD64 servers or clients, macOS client sessions, Windows or WSL. The host browser and Node.js harness do not establish client support on those platforms.
