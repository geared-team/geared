# Connect agents and the Geared CLI

## Connect an agent

Open http://localhost:4000/setup. The page has three steps:

1. Make an ingest token. Before the first person exists, click "Make a token": Geared makes one token for the org. A signed-in person clicks "Make my token": Geared makes a token for that person. Geared shows the token once, and the commands on the page contain it. A single developer on one machine can skip this step.
2. Copy the command for Claude Code or Codex into a terminal. The command sets the variables only for that process, so it changes no file.
3. Give the agent a prompt. The page shows "waiting" until the first event arrives, then links to the overview. The overview shows the numbers also for a team of one person.

The commands use the address that your browser used to open Geared. Open Geared with the address that the machines of the agents can reach. When the browser opened `localhost`, the commands use `127.0.0.1`: an agent can try the IPv6 address `::1` first, and Compose publishes the port only on `127.0.0.1`.

Below the three steps, the page shows the configuration that keeps telemetry on for every session on the laptop, the hooks that link pull requests, and the other agents. It also shows when Geared received the last event from each agent. The setup page is for the laptop of the signed-in person. The admin page has the rollout to many laptops: org and team tokens, the managed settings for Claude Code, the Cursor team export and the GitHub access.

Geared accepts OTLP over HTTP with protobuf or JSON, on `POST /v1/metrics` and `POST /v1/logs`. It also accepts bodies compressed with gzip. Agent hooks send JSON to `POST /v1/hooks`.

To send 1 to 100 hooks, use `POST /v1/hooks/batch`. Send the bearer token only in the HTTP request. Give each event a unique, nonempty string ID. Use lowercase `x-geared-*` headers with string values. Set `x-geared-time` to the original Unix time in milliseconds.

```json
{"events":[{"id":"a","headers":{"x-geared-agent":"codex","x-geared-time":"1797440000123"},"body":{"session_id":"s1","hook_event_name":"Stop"}}]}
```

The server returns HTTP 200 with `{"accepted":["a"],"rejected":[]}` after the database commits the rows. Keep the original ID, data and time on retries. The server returns the ID again without adding duplicate rows. The server rejects events without rows or with times more than 30 days old or 5 minutes ahead. An invalid list or a missing, empty, or duplicate ID gives HTTP 400. Retry the same batch after HTTP 503.

### When an agent stops sending data

Open **Data health** at `/data-health`. Check the date range, team and agent filters. A quiet agent can mean that nobody used it.

Geared checks each agent for each visible person over the last 30 days of the selected period or the full period if shorter. It lists a channel if it has no event or its last event precedes the requested end by at least 7 days. An older event still counts as **Present** in the coverage table. If an agent has no events at all, extend the period to include its last session.

- **OpenTelemetry**. Check the exporter address and ingest token in the agent settings. The Geared client cannot replay these events. Cursor requires Enterprise for OpenTelemetry. OpenCode uses only the plugin.
- **Hook or plugin**. Run `geared doctor` on the affected machine to check the destination and local writes. Run `geared status` to see the current queue and last error. After you correct the cause, run `geared sync` for pending events or `geared retry` for failed events.
- **Both channels**. Check the connection and the ingest token. Keep the original credentials until the queue drains.

Compare **Last event** with **Last received** in **Machine diagnostics**. A recent delivery can contain older events. Cloud administrators can see the last reported queue here. Community administrators can also check **System health** for server and queue details.

Restart the agent. Send a prompt in a new session. Refresh **Data health** and check for new events on each supported channel.

### What the Geared client adds

OpenTelemetry alone is enough to see a Claude Code session on the overview. A test from empty volumes with a captured Claude Code session (OpenTelemetry only, 3 prompts over 11 minutes) showed:

- On the overview: 1 interactive session, its token cost, 3 prompts, the share of short prompts, the time that the agent waited for a person (median 6 min), 0.2 human hours and the work type of the session.
- On the session page: the duration, the cost, the requests, the tokens and a timeline of prompts and model requests.
- Leverage and Cost per change had no numbers, because Geared knew no commit and no pull request of the session.

Human hours come from the OpenTelemetry prompts when a session has no hook prompts (see "Human hours").

The hooks and the Geared client add these facts:

- The SHA of each `git commit` and the URL of each `gh pr create`. With `GEARED_GITHUB_TOKEN`, Geared then finds the merged pull requests, and Leverage and Cost per change get numbers.
- The end of each turn (Stop), so the turns, the waits and the human hours are exact.
- The features of each prompt for the turn classes, the subagents, the permission prompts, the interrupts, the configuration fingerprints and the names of the installed skills.

The client is a Rust program. Its source is in the public repository [geared-team/geared-cli](https://github.com/geared-team/geared-cli). Each Geared server serves its own client, and Homebrew has it too. The setup page shows one command that installs it and adds the hooks (see "Install and update the client").

### Ingest tokens

Agents send an ingest token in `Authorization: Bearer <token>` to `/v1/logs`, `/v1/metrics` and `/v1/hooks`.

A token belongs to a person, to a team or to the whole org. Geared shows a token only once and keeps only a SHA-256 hash.

- **Person token:** each signed-in person makes their own tokens on `/setup`, for example one for each laptop. A person token is only for the machines of its person. Do not use it in managed settings or in a team export, such as the Cursor OpenTelemetry export. The account page (`/account`, open it from your email in the sidebar) lists your tokens, shows when each token sent its last request, to the nearest 5 minutes, and revokes a token. A person token puts the email of its person in `user.email` on every row. Geared replaces the `user.email` that the agent sends, and the `user_email` of the hook. A member can make a token only after an admin made the first token.
- **Org token and team token:** an admin makes them on `/admin`, for a rollout to many laptops, for example with MDM. An org token keeps the `user.email` and the `team.name` that the agent sends. A team token decides the team of the data: Geared replaces the `team.name` that the agent sends, and the `x-geared-team` header of the hook, with the team of the token.

To use a token from `/admin`, open `/setup` and paste the token. The setup page puts it into each configuration.

Use the same token for OpenTelemetry and for the hooks. When OpenTelemetry sends with an org token and the hooks with a person token, the session takes the person from OpenTelemetry. `geared install` puts its token into both. For Codex, put the token into the `[otel]` block of step 2 again after you make a new token.

When an admin removes a person, Geared revokes the tokens of that person.

Production rejects requests without a valid ingestion token with HTTP 401. Revoking every token keeps ingestion closed.

Check the local queue with `geared status` before you change tokens. Keep the original credentials until the queue drains.

Each agent sends the token in a different setting:

- **Claude Code:** `OTEL_EXPORTER_OTLP_HEADERS="Authorization=Bearer <token>"`.
- **Codex:** `headers = { "Authorization" = "Bearer <token>" }` in the two `otlp-http` exporters.
- **Gemini CLI:** `telemetry.otlpHeaders` in `~/.gemini/settings.json`.
- **Hooks:** Install the client with the same server and token. Each hook uses the saved credentials for that server.

### Claude Code

Use the temporary command in Setup for one session. Enter the token at the terminal prompt. Avoid putting credentials in shell history.

To send data from every session, add the same variables to the `env` block in `~/.claude/settings.json`. To link pull requests to sessions, run the install command from the setup page. It installs the Geared client and adds the hooks (see "Install and update the client"). For every machine in a company, put both blocks in `managed-settings.json`, with an org token or a team token. The admin page shows the blocks under "Roll out to many laptops", with the token that the admin made last. A person token puts the email of its person on the data of every machine.

Claude Code exports metrics every 60 seconds and events every 5 seconds. Set `OTEL_METRIC_EXPORT_INTERVAL=10000` to get metrics every 10 seconds.

`OTEL_LOG_TOOL_DETAILS=1` lets the permission report show Bash commands and suggest rules such as `Bash(git status *)`. Geared keeps only the command and its subcommand, for example `git status`, and removes the full command. The same variable gives the names of the skills of a person, a project or a plugin. Without it, Claude Code sends `custom_skill` instead of the name, and the toolset page counts these runs without a name.

### Codex

Install the client from Setup before starting an authenticated session. Keep the exporter headers in the local Codex configuration.

Check `~/.codex/config.toml` after you run `geared install`. If it has no `[otel]` block, add the block from the setup page. Codex runs a new hook only after you trust it in `/hooks`.

Codex sends tokens but no cost. Geared estimates the cost from the tokens and the list prices in `config :geared, :model_prices`, and marks it as estimated. The estimate leaves out long context prices, cache write prices and fast mode, so it can be low. A model without a price has no cost.

### Gemini CLI, Cursor and OpenCode

The setup page shows the configuration for each one.

- **Gemini CLI:** OpenTelemetry over HTTP (`telemetry.otlpProtocol: "http"` in `~/.gemini/settings.json`) and hooks on `AfterTool`, `BeforeAgent`, `AfterAgent`, `Notification`, `SessionStart` and `SessionEnd`. Geared maps the documented event names, but it has no capture of real Gemini CLI data yet. Gemini CLI sends no cost, so Geared estimates it from the tokens and the Gemini prices in `config :geared, :model_prices`.
- **Cursor:** hooks in `~/.cursor/hooks.json` on `afterShellExecution`, `postToolUse`, `postToolUseFailure`, `beforeSubmitPrompt`, `afterAgentResponse`, `stop`, `sessionStart` and `sessionEnd`. They give commits, pull requests, turns, interrupts, session ends and the person. Cursor sends OpenTelemetry only on the Enterprise plan, and its Admin API gives daily totals for each person without sessions, so Geared does not use them yet. Cursor sessions show without tokens or cost.
- **OpenCode:** a plugin, `priv/opencode/geared.ts`, that sends the prompts of a person, shell commands, turn ends and the tokens and cost of each step to the Geared client. The prompt goes through the client as a `UserPromptSubmit` event, so only its length and fixed features leave the machine, and OpenCode sessions get turns and human hours. OpenCode 1.x sends the prompt from the `chat.message` hook, and 2.x from the session `prompt` hook. The current OpenCode documentation does not list the 1.x hook, so it is not verified. The 2.x documentation lists no turn end, so a 2.x turn ends at the last event before the next prompt when the event stream has no `session.idle`. OpenCode has no OpenTelemetry metrics. The plugin follows the OpenCode documentation and is not tested with a real OpenCode yet.

### Variables that Geared uses

- A team token sets the team, and a person token sets the person. With an org token or on a server without tokens, `team.name` in `OTEL_RESOURCE_ATTRIBUTES` sets the team.
- Geared sums delta metrics only. Delta is the default of both agents. Do not set `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE=cumulative`.
- Geared does not need prompt text. Keep `OTEL_LOG_USER_PROMPTS` unset.

## The Geared client

The Geared client is a small Rust program in [geared-team/geared-cli](https://github.com/geared-team/geared-cli). It works like the local agents of other tools: the hook writes, and a background process sends.

1. `geared hook` reads the hook event on stdin. It keeps tool calls (the SHA of `git commit` and the URLs of `gh pr create`, the others as sizes), prompts (as lengths and features), and the IDs and fixed values of other events. It saves the events in the SQLite database `~/.geared/events.db`. It always exits 0.
   - For `git commit`, it sends only the short SHA from the output, as `commit_sha`. For `gh pr create`, it sends only the pull request URLs from the output, as `pr_urls`. The client finds these commands and values with the same rules as the server. The command, the commit message and the rest of the output never leave the machine.
   - For a tool call that is not a commit or a pull request, it sends only the tool name and the sizes in bytes of the input and output. The content never leaves the machine.
   - For a Codex `exec` call (code mode), it also sends `mcp_tools`: the MCP tools that the code calls (`tools.mcp__<server>__<tool>`), with the number of references to each. At most 50 names. The code never leaves the machine.
   - For a prompt, it sends only the length, the origin and the features in the table below. Only the client sees the text.
   - For any other event, it sends only the fields in the table below. The last assistant message, the notification text, the tool input of a permission request, the transcript paths and the working folder never leave the machine. An unknown field is never sent.
   - At `SessionStart`, it adds hashes (FNV-1a) of `CLAUDE.md` and `AGENTS.md` in the project and in the user folders. Only the hashes leave the machine.
   - At `SessionStart`, it also adds the names of the installed skills (see "Skills").
   - At `SessionStart` in Claude Code, it also adds the toolset: the names of the MCP servers (`.mcp.json` in the project, and `mcpServers` of `~/.claude.json` for the person and for the project), the plugins that `enabledPlugins` turns on in the settings files, and the number of allow and deny rules in these settings files. It sends only names and counts. The commands, the arguments, the environment values and the rules never leave the machine. Each list has at most 100 names. Other agents keep their MCP servers and rules in other files, so they send no toolset.
   - At `Stop` and `SessionEnd` in Claude Code and Codex, it adds the context sizes of the session, as `geared_context`. It reads them from the transcript of the agent (Claude Code) or the rollout file (Codex): for each MCP server, the number of tools that the agent lists and loads and their sizes in bytes, and for each skill, the size of its line in the skill list. It sends only names, counts and byte lengths. Each send has the totals of the session so far. The client sends no `geared_context` when it finds no line that it reads. See `docs/research/mcp-context-cost.md` for the rules.
   - On every event, it sends the repository of the folder as `host/owner/name` in the `x-geared-repo` header, for example `github.com/acme/api`. A user name, a password or a token in the remote URL never leaves the machine, and a remote that is a folder on the machine sends nothing. Geared uses the GitHub repository where a session starts for the cost split by repository when the session has no commit or pull request.
2. Then it starts `geared sync` in its own process group, so the agent does not wait for it.
3. `geared sync` sends up to 100 events per request. It removes only the events that Geared acknowledges. After a network error or a 5xx, it waits 1 s, then twice as long each time, up to 60 s. After 5 minutes it stops. The next hook starts a new sync.
4. The database keeps rejected events. Run `geared retry` after you fix the cause. The client imports old queue and failure files on the first sync or status check.
5. Only one sync runs at a time. Geared ignores an event that it already has, so a second send is safe.

The client puts the time of each event in the `x-geared-time` header, in Unix milliseconds, when it queues the event. So a hook time and an OpenTelemetry time keep their order also in the same second. Geared also accepts the Unix seconds of older clients: it reads a value under 10^11 as seconds. For times more than 30 days old or 5 minutes ahead, the batch endpoint rejects the event. The single event endpoint uses the arrival time.

Older clients sent the command and the output of `git commit` and `gh pr create`. Geared still accepts that shape, reads the SHA and the URL from it with the same rules, and stores nothing else.

The fields that the client sends. A field with a fixed list of values sends `other` for a value that is not in the list, so it never carries free text.

| Event | Field | Values |
|---|---|---|
| Every event | `hook_event_name`, `session_id`, `conversation_id`, `prompt_id`, `turn_id` (Codex), `agent_id`, `agent_type`, `model`, `source`, `user_email` | IDs and names from the agent |
| Every event | `permission_mode` | `default`, `plan`, `acceptEdits`, `auto`, `dontAsk`, `bypassPermissions`, `other` |
| Prompt (`UserPromptSubmit`, `BeforeAgent`, `beforeSubmitPrompt`) | `prompt_length` | Characters of the prompt, not bytes |
| Prompt | `prompt_origin` | `agent` (`<agent-message`), `cross_session` (`<cross-session-message`), `task` (`<task-notification`), `human` |
| Prompt | `own_length` | Characters outside paste blocks: `0`, `1-19`, `20-99`, `100-499`, `500-1999`, `2000+` |
| Prompt | `paste_ratio` | `none`, `low` (under 50% of the characters in `<pasted_content>` blocks), `high` (50% or more) |
| Prompt | `paste_estimated` | `true` when the prompt has no `<pasted_content>` marker. The ratio is then `high` for 10 lines or more, else `none`. Only Claude Code marks pastes. |
| Prompt | `structure` | A list of `code_block`, `stack_trace`, `diff`, `url`, `file_path`, from fixed rules on the whole prompt. An empty list when none applies. |
| Prompt | `ack` | `continue`, `approve`, `retry` or `none`. The own text, in lowercase and without punctuation and words such as "please", must match a fixed phrase list exactly. The list has English, German, French, Spanish and Portuguese phrases. |
| Commit (`git commit`) | `tool_use_id`, `tool_name`, `commit_sha` | The call ID, the tool name and the short SHA: 7 to 40 hex digits |
| Pull request (`gh pr create`) | `tool_use_id`, `tool_name`, `pr_urls` | The call ID, the tool name and a list of `https://github.com/<owner>/<name>/pull/<number>` URLs |
| Prompt, Cursor `stop` and `afterAgentResponse` | `generation_id` | The Cursor ID of the message |
| Turn end (`Stop`, `AfterAgent`) and Cursor `afterAgentResponse` | `ended_with_question` | `true` when the last response ends with a question mark, after trailing Markdown. Only when the event has the response text. Codex `Stop` does not. |
| Any other event with the lists | `background_tasks`, `session_crons` | The number of items in each list |
| Cursor `stop` | `status` | `completed`, `aborted`, `error`, `other` |
| `Notification` | `notification_type` | `permission_prompt`, `idle_prompt`, `elicitation_dialog`, `agent_needs_input`, `agent_completed`, `ToolPermission` (Gemini CLI), `other` |
| `PermissionRequest` | `tool_name` | The tool name |
| `PostToolUseFailure`, `postToolUseFailure` | `tool_use_id`, `tool_name`, `is_interrupt` | IDs, the tool name and a boolean |
| `SessionStart`, `sessionStart` | `geared_config` | Hashes of the configuration files, and `skills`: a list of `name`, `scope` (`project` or `personal`) and `folder` (only when it differs from the name), `description_bytes` (only when the skill has a description) and `body_bytes` (only when the skill has text after the front matter). Names and lengths only, at most 100 skills of at most 64 characters each. |
| Cursor `sessionStart`, `sessionEnd` | `is_background_agent` | `true` or `false` |
| Codex `PostToolUse` of `exec` | `mcp_tools` | A map from a tool name (`mcp__` and letters, digits and `_`, at most 200 bytes) to a count of 1 or more. At most 50 names. Geared drops the whole map when one entry is not valid. |
| Claude Code and Codex `Stop`, `SessionEnd` | `geared_context` | `mcp_servers`: at most 50 entries of `name`, `listed_tools`, `loaded_tools`, `listed_bytes`, `loaded_bytes` (integers of 0 or more) and `deferred` (`true` when the agent lists tools by name only and loads a definition on demand). `skills`: at most 200 entries of `name` and `listed_bytes`. Names have 1 to 64 characters. Geared drops the whole field when one value is not valid. |
| Claude Code `Interrupt` | `source`, `reason` | The client keeps only known categories. |
| Claude Code `StopFailure` | `error` | The client discards error text and message content. |
| Claude Code and Codex `PreCompact`, `PostCompact` | `trigger` | The client keeps only `auto` or `manual`. It discards instructions and summaries. |
| `SessionEnd`, `sessionEnd`, Codex `Interrupt` | | Only the fields of every event. The client does not send the reason, the status, the duration or the error message. |
| OpenCode `Usage` | `message_id`, `tokens`, `cost` | Numbers from the plugin |

The setup page installs these hooks:

- **Claude Code:** `PostToolUse`, `PostToolUseFailure`, `UserPromptSubmit`, `Stop`, `SessionStart`, `SessionEnd`, `SubagentStart`, `SubagentStop`, `PermissionRequest`, `Notification`, `Interrupt`, `StopFailure`, `PreCompact`, `PostCompact`.
- **Codex:** `PostToolUse`, `UserPromptSubmit`, `Stop`, `SessionStart`, `SessionEnd`, `SubagentStart`, `SubagentStop`, `PermissionRequest`, `Interrupt`, `PreCompact`, `PostCompact`.
- **Gemini CLI and Cursor:** see "Gemini CLI, Cursor and OpenCode".

Each hook has a timeout of 3 s, the maximum for the Codex `Interrupt` hook.

Upgrade the server before you install the batch client. Run `geared status` to see the pending, delayed and failed counts and the last error.

### Install and update the client

Install the client with Homebrew on macOS or Linux:

```sh
brew install geared-team/tap/geared-cli
geared install --server https://ingest.example.com --token-stdin
```

Run `brew upgrade geared-cli` to get a new version. For a Homebrew install, the hook command is `<prefix>/bin/geared` (for example `/opt/homebrew/bin/geared`), so the hooks still work after `brew upgrade`.

Use a client with `--token-stdin` support. Replace the example hostnames with your own. Enter the token at the hidden prompt. A server with bundled clients also provides an installer in Setup.

```sh
curl -fsSL https://app.example.com/install.sh | sh -s -- --token-stdin
```

1. `/install.sh` is a POSIX sh script with the URL of the server in it. It finds the OS (`uname -s`) and the CPU (`uname -m`).
2. It downloads `/client/geared-<target>` to `~/.local/bin/geared` and checks the SHA-256 from `latest.json`. The server puts the SHA-256 into the script.
3. The installer reads the token in Bash and sends it to `geared install` through standard input. The client saves the server and token in its local configuration.
4. Restart Claude Code to load the hooks.

`geared install` keeps every other hook and key. It replaces only the hooks that run `geared hook`, so a second run gives the same file. The first run saves the old file as `settings.json.before-geared`. The hook command is the absolute path of the binary and `hook --agent <agent>`. It reads the server and the token from the config. The `--server` and `--token` flags of older installs still work.

For Claude Code, the command also sets the telemetry variables in the `env` block of `~/.claude/settings.json` (metrics and logs over OTLP to the server, with the token as a bearer header), so cost and tokens arrive with no other step. It keeps the other `env` keys. The new client also configures the Codex logs and metrics exporters in `~/.codex/config.toml`. Restart Codex to apply the settings. For older clients, follow step 2 on the setup page.

`geared update` reads `latest.json` from the latest GitHub release of geared-team/geared-cli. When that release is newer than its own, it downloads the file for this OS and CPU from that release, checks the SHA-256 and renames the file over the binary. It refuses an older release. It needs access to github.com: a machine without it runs the install command of its Geared server again. Clients before 0.3.0 update from `<server>/client/latest.json`. A Homebrew binary does not change: the command tells you to run `brew upgrade geared-cli`. `geared version` prints the Cargo version and the git commit of the build.

The server serves `/install.sh`, `/client/latest.json` and `/client/geared-<target>` without a login. The binaries hold no secret, and the token stays with the person. The server serves only the four names below, never a path from the URL:

- `geared-aarch64-apple-darwin` and `geared-x86_64-apple-darwin`, built on a macOS runner.
- `geared-x86_64-unknown-linux-musl` and `geared-aarch64-unknown-linux-musl`, static Linux binaries built with `cargo-zigbuild`.

The [server release workflow](releases.md) verifies a pinned [Geared CLI](https://github.com/geared-team/geared-cli) manifest before it bundles the four clients.

To read the pull requests from GitHub:

1. Set `GEARED_GITHUB_TOKEN` to a token that can read pull requests and contents.
2. Wait for the hourly sync, which starts 1 min after Geared starts. To read GitHub now, click "Sync with GitHub" on the delivery page, or run `mix geared.outcomes`.
3. In a release, run `bin/geared rpc "Geared.Outcomes.sync()"` while the server runs.

The delivery page shows the time of the last stored pull request next to the button, for example "Synced 12 min ago". A merged pull request is not read again, so this time does not change when a sync finds nothing new.

Rules of the metrics:

- Merge rate is merged pull requests divided by merged and closed pull requests. Open pull requests are not in the rate.
- The cost of a session is split evenly across the pull requests that it is linked to. Cost per merged pull request is an estimate.
- A merged pull request is not read again. A closed pull request is read again, because it can be reopened.
- Review load: reviews per pull request, the time to the first review, pull requests with changes requested, and the share that the busiest reviewer reviewed.

## First session checks

The [Linux ARM64 rehearsal](first-session-arm64.md) and [emulated Linux AMD64 rehearsal](first-session-amd64.md) used Geared Community v0.2.0. Each test sent synthetic events for all five agents. Both tests checked Setup, System health and session links. They did not check live provider accounts.

On macOS ARM64, the published CLI 0.6.4 configured Claude Code and Codex in an isolated home. A local receiver accepted a synthetic hook for each of the five agents. The CLI reported an oversized event and delivered the next valid hook.

A hook can confirm a session before the agent sends usage. On the Token cost page, **Not priced** means that no request in the selection has a price. The chart leaves the corresponding CSV cell empty. A reported cost of $0.00 is a known price.
