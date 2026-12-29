# First sessions on Linux amd64 with Geared Community v0.2.0

On 29 December 2026, Geared showed one synthetic session for each of five agents. All five links opened the correct session and timeline. The test used the release CLI with synthetic inputs. No provider account or live agent sent data.

**Startup required a workaround under emulation.** The first migration exited with status 1. Erlang reported `error:undef` in `prim_tty:tty_create/1` and then `nouser`. A retry with `ERL_FLAGS="+JMsingle true +S 2:2"` on both `migrate` and `geared` succeeded. The test did not isolate the effect of each flag.

## Release and setup

- Docker Desktop 4.25.2 ran Engine 24.0.6 and Compose 2.23.0 on Apple silicon. Docker reported `linux/amd64` for the application image. The server and CLI containers returned `x86_64` from `uname -m`. PostgreSQL 17.12 ran on Linux ARM64.
- The [v0.2.0 release](https://github.com/geared-team/geared/releases/tag/v0.2.0) Compose file matched its published SHA-256 checksum. The image index matched the Compose digest `sha256:6d3670115d072d406524e0f44b43b650f39f3f92e054b72030fb7377f959f7f7`. A temporary override selected its Linux amd64 manifest `sha256:850774de04583d61bba401f8f7db3f809280a9f95cd7d06143a08705752ee1fc` for both services.
- Compose project `fs8fktfgdz` started with empty volumes. Only `127.0.0.1:48379` exposed the server. A separate CLI container shared the server network namespace and used `http://127.0.0.1:4000` on loopback.
- After the retry, `docker compose up -d --wait` reported healthy services. `/readyz` returned `ok`. The server command `bin/geared-server doctor --json` returned `ready: true`.
- The [quickstart](quickstart.md) link from `bin/setup` opened the first administrator form. The administrator saved `Etc/UTC` and 45 days of raw data retention, then created a personal token in Setup.
- The server's client manifest matched the release file. The Linux x86-64 binary matched its checksum and reported `0.6.3+bc243075642e`. The test ran `geared install --server http://127.0.0.1:4000 --token-stdin` in a temporary home. The first install configured Claude Code alone. After creation of `~/.codex`, a second install configured both agents.
- A separate temporary home with a Codex directory also passed the Setup installer with its hidden token prompt. Only the loopback address changed in the script. Both installations passed all seven `geared doctor` checks, including authentication, queue writes, hooks and OpenTelemetry.

## Agent evidence

The test supplied synthetic JSON to the installed hook commands for Claude Code and Codex. It used the commands from `/setup/more` for Gemini CLI and Cursor. A Node.js harness called the OpenCode plugin from the same page. The plugin invoked the Linux CLI through a Docker command wrapper.

The test sent JSON fixtures directly over the OpenTelemetry Protocol (OTLP). All four log requests to `/v1/logs` and both metric requests to `/v1/metrics` returned HTTP 200. Database queries confirmed 20 hook events, four OTLP request events and two metric points. Each session had one turn start and one turn end.

| Agent and session link | Synthetic input | Observed session |
| --- | --- | --- |
| Claude Code · `/sessions/first-claude_code` | Four hooks, `claude_code.api_request` and a lines-added metric | One request, 1,000 input tokens, 150 output tokens, seven added lines and $0.13 reported cost. |
| Codex · `/sessions/first-codex` | Four hooks, `codex.sse_event` with `response.completed` and a 1,000 ms turn metric | One request, 2,000 input tokens and 250 output tokens. The detail page rounded the estimate to $0.01. |
| Gemini CLI · `/sessions/first-gemini_cli` | Four hooks including `BeforeAgent` and `AfterAgent`, plus `gemini_cli.api_response` | One request with 200 uncached input tokens, 1,000 cached tokens and 110 output tokens including 30 thinking tokens. Data health reported no price for `gemini-3-pro`. |
| Cursor · `/sessions/first-cursor` | Five hooks from `sessionStart` through `sessionEnd`, then a separate Enterprise export fixture | Hooks alone showed zero requests, zero tokens and no price. The export added one request, 3,000 input tokens, 350 output tokens and an estimated $0.01 to the same session. |
| OpenCode · `/sessions/first-opencode` | The 2.x plugin callbacks received `prompt`, `session.step.ended` and `session.idle`. | Three plugin events produced one request, 4,000 input tokens, 450 output tokens and $0.24 reported cost. No OTLP input was necessary. |

## Authenticated checks

The test used the administrator session cookie for HTTP requests and LiveView connections. A temporary Chrome profile loaded the charts and session pages after the initial loading message. The checks used the rendered values and links.

- **Setup** initially showed no events for any agent. After ingestion, it marked the first event complete and linked to the OpenCode session. All five rows showed hook timestamps. Claude Code, Codex and Gemini CLI also showed OpenTelemetry timestamps.
- **Before the Cursor export**, Data health showed OpenTelemetry coverage for zero of one people across all applicable agents. Only Cursor lacked that channel. Spend showed three priced sessions out of five. The daily calendar and weekly ratios showed $0.38 and zero merges. Weekly ratios showed no spend per merge.
- **After the Cursor export**, Setup showed a Cursor OpenTelemetry timestamp. The fixture used an organization token from Admin rollout, the same synthetic email and the same conversation ID. Data health showed full coverage for both channels. OpenCode still showed no OpenTelemetry timestamp. Spend showed four priced sessions out of five. The daily calendar showed $0.39 for 29 December.
- **Sessions** listed five rows before and after the export. Each detail link returned HTTP 200 and displayed the expected agent, session ID and timeline. The latest-session link from Setup also returned HTTP 200.
- **System health** at `/settings/system` showed Geared 0.2.0, one current CLI installation and two active tokens after the export. It showed receipt times for both channels and zero pending sessions or hour changes. The last CLI report showed one pending event before delivery. The final local `geared status` showed zero queued, failed or retrying events.

## Coverage limits and cleanup

This run did not test native amd64 hardware, an amd64 database, an ARM64 server or clients on other platforms. It did not test Homebrew, live agent startup, Codex hook approval, provider exports, Cursor Enterprise access or OpenCode 1.x. The fixtures verify how Geared processes these inputs. They cannot confirm what an agent version emits or what a provider bills.

The test removed the CLI container, Compose containers, project network, volumes, downloaded amd64 image and temporary files. No global agent settings changed.
