# Geared

Geared is self-hosted analytics for people and teams that use coding agents. It receives the OpenTelemetry data that Claude Code and Codex export. It shows sessions, tokens, cost, output, edit decisions, active time, tool errors and permission prompts.

Geared reports for the whole org and for each person. Teams are optional and off by default. Admins and leads see the numbers of every person. A member sees the org totals and only their own person page. The adoption page compares the people, and each person has a page with their own numbers for each week, their agent profile, their supervision load, their sessions and their pull requests (see "Per-person numbers"). People are identified by the email that the agent sends. The stored rows keep only the attributes that Geared reads, including `user.email` and the account ID that identifies a person without an email (see "What Geared stores"). After the first person exists, everyone must log in, and each person sees only the data of their role (see "People, roles and login").

## Run Geared

### Try Geared on your laptop

You need Docker or Podman with Compose. Three commands show your own Claude Code session on the Geared overview. You do not need the source code, an account or a token.

1. Download the Compose file and start Geared:

   ```sh
   curl -fsSL https://geared.team/compose.yaml -o compose.yaml
   docker compose up -d
   ```

2. Open http://localhost:4000/setup.
3. Copy the Claude Code command from step 2 of the setup page into a terminal. Then give Claude Code a prompt. On this machine, the command is:

   ```sh
   CLAUDE_CODE_ENABLE_TELEMETRY=1 \
   OTEL_METRICS_EXPORTER=otlp \
   OTEL_LOGS_EXPORTER=otlp \
   OTEL_LOG_TOOL_DETAILS=1 \
   OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4000 \
   claude
   ```

4. Open http://localhost:4000. The overview shows your session about 5 s after the first prompt.

With Podman, write `podman compose` in place of `docker compose`. `podman compose` needs a Compose provider: `docker-compose` or `podman-compose`. The path worked with both, with Compose v2.23 and with podman-compose 1.2.0.

- Nobody logs in, because Geared runs open until the first person exists. Every visitor has the access of an admin, so the overview shows the numbers of your team of one person. The port listens only on 127.0.0.1, so other machines cannot open Geared. To add a login, see "Add the first admin".
- OpenTelemetry alone shows the session, its cost, tokens, prompts, tool calls and human attention. The Geared client adds commits and pull request links, so Leverage and Cost per change get numbers (see "What the Geared client adds").
- To stop Geared, run `docker compose down`. To also delete all data, run `docker compose down -v`.

The times of this path on a Mac, with Podman 4.8 in a QEMU machine with 4 CPUs and Compose v2.23, in three runs from empty volumes:

| Step | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| `curl` downloads `compose.yaml` | 0.1 s | 0.1 s | 0.1 s |
| `docker compose up -d` returns | 3.2 s | 3.1 s | 3.1 s |
| The first page answers | 2.1 s | 2.1 s | 2.2 s |
| A script posts a captured Claude Code session | 0.6 s | 0.5 s | 0.6 s |
| The overview shows the session | 0.3 s | 0.2 s | 0.2 s |
| Total | 6.4 s | 6.0 s | 6.2 s |

- The images were already on the machine, so the pull is not in these times. The images are about 210 MB with gzip: Geared 51 MB and PostgreSQL 17 161 MB. At 100 Mbit/s, the pull adds about 17 s. This number is a calculation, not a measurement.
- `curl` read `compose.yaml` from the disk, because https://geared.team/compose.yaml does not exist yet.
- The agent step sent a real Claude Code capture (`test/support/fixtures/claude_interactive_*.json`) with new times and a new session ID, in place of a live Claude Code session. Claude Code sends its events about 5 s after each prompt, and its metrics every 60 s.
- The check for the overview read the page through the LiveView socket, as a browser does, and looked for "Sessions 1".
- The times do not include the time that a person needs to read and type.

### With Docker Compose

1. Download `compose.yaml` (see "Try Geared on your laptop"), or use the file in this folder.
2. Run `docker compose up -d`.
3. Open http://localhost:4000. The overview links to the setup page.
4. On the setup page, make a token, run the command for your agent, and wait for the first event (see "Connect an agent").

Compose pulls the image in `GEARED_IMAGE`. The default is `georgeguimaraes/geared:latest`. The "Image" workflow builds it for linux/amd64 and linux/arm64 at each version tag (`v1.2.3`), and pushes the tags `1.2.3`, `1.2` and `latest`. A manual run of the workflow pushes `edge` and the commit SHA. To use your own build, run `docker build -t georgeguimaraes/geared .` in this folder before `docker compose up -d`. The build took 94 s on 4 CPUs.

At the first start, Geared makes a random secret key and keeps it in the `data` volume. The key signs the login cookies, so keep the volume. To use your own key, set `SECRET_KEY_BASE`.

Set these variables before `docker compose up -d` when you need them:

- `GEARED_BIND`: the host address of the port. The default is `127.0.0.1`, so only this machine can open Geared. On a team server, set `GEARED_BIND=0.0.0.0`, so the agents on other machines can send. Before other people can reach Geared, add the first admin and make an ingest token.
- `GEARED_PORT`: the port on the host. The default is 4000.
- `PHX_HOST`, `PHX_URL_PORT` and `PHX_URL_SCHEME`: the public URL in the login emails. The setup page shows the address that your browser used.
  - Without `PHX_HOST`, the pages work by name and by IP address over plain HTTP.
  - Without `PHX_URL_PORT`, the URL uses `GEARED_PORT`.
  - Behind a TLS proxy, set `PHX_HOST` to the public host name. The pages then work only on that host.
- `GEARED_ADMIN_EMAIL`: the first admin (see "Add the first admin").
- `GEARED_INGEST_URL`: the address that agents send to, if it is not the address of the pages. For example `https://ingest.example.com` next to `https://app.example.com`. The setup page puts it into the agent commands.
- `GEARED_GITHUB_TOKEN`: GitHub access for pull request outcomes. With a token, Geared reads GitHub every hour.
- `GEARED_GITHUB_SYNC`: set it to `off` to stop the hourly GitHub sync. The "Sync with GitHub" button still works.
- `GEARED_TIMEZONE` and the SMTP variables: see the sections below.

To change a variable later, set it and run `docker compose up -d` again. Compose starts Geared again with the new value in about 15 s.

### With Elixir

You need Elixir 1.18 or later and PostgreSQL 15 or later.

1. Run `mix setup` to install dependencies and create the database.
2. Run `mix phx.server`.
3. Open http://localhost:4000.

Set `GEARED_TIMEZONE`, for example `America/Sao_Paulo`, to put the day and week buckets of the charts in your time zone. The default is UTC.

## People, roles and login

Geared runs open until the first person exists. Everyone who can open it sees all data, and nobody logs in. After the first person exists, every page needs a login.

People log in with a magic link. A person enters their email on the login page, and Geared sends a link that works once, for 15 minutes. There is no registration: an admin invites each person by email.

### Add the first admin

While no person exists, Geared writes a link with a setup code to its log at each start. The link opens the page "Create the first admin". This way needs no email:

1. Run `docker compose logs geared | grep first-admin`. Without Docker, read the log of `mix phx.server`.
2. Open the link, for example `http://localhost:4000/first-admin/<code>`.
3. Enter your email and click "Create the admin and log in".

The page adds you as an admin and logs you in. After the first person exists, the page gives 404, also with the right code.

The rules of the page:

- The code comes from the secret key: 128 bits. It stays the same after a restart and on every machine of the instance. A wrong code gives 404.
- Only a person who can read the log gets the code. The magic links of a server without `SMTP_HOST` also go to the log, so the log already needs this protection.
- The page does not trust the address of the request. In a container, a request from the host comes from the container network, not from 127.0.0.1. Behind a proxy on the same machine, every request from the internet comes from 127.0.0.1. Geared ignores `X-Forwarded-For`, which a client can forge.

You can also use `GEARED_ADMIN_EMAIL`:

1. Set `GEARED_ADMIN_EMAIL` to your email, for example `GEARED_ADMIN_EMAIL=ana@acme.com mix phx.server`. With Docker Compose, export the variable before `docker compose up`.
2. Start Geared. At each start, Geared adds this person as an admin, or makes the existing person an admin.
3. Open http://localhost:4000/users/log-in and enter the email.
4. Open the link in the email.

### Roles

- **admin:** sees all data. Invites people, sets their roles, makes ingest tokens and manages the optional teams on `/admin`.
- **lead:** sees all data: the adoption page, every person page and every session.
- **member:** sees the org totals on the aggregate pages, and only their own person page and sessions. A member who opens the adoption page goes to their own person page. A member who opens the page of another person goes back to the home page.

Access does not depend on teams. One function, `Geared.Accounts.analytics_filters/3`, decides what each person can read.

### Teams (optional)

Teams are off by default. The team filter and the team breakdowns show only when the org uses teams: an admin added a team on `/admin`, or put a person in a team. A team on the admin page has the same name as `team.name` in the data. A team that an older setup page made for a token does not turn the teams on. When an admin removes a team, its tokens keep working without a team.

Geared compares the email of a member with `user.email` in the data. The two must be the same, letter case included.

### Login emails

- **Dev:** Geared keeps the emails in memory. Open http://localhost:4000/dev/mailbox to see them. The login page shows a link to the mailbox.
- **Tests:** the Swoosh test adapter keeps the emails in the test process. No email leaves the machine.
- **Production:** set the variables below. Geared sends the emails over SMTP with STARTTLS.
  - `SMTP_HOST`: the SMTP server, for example `smtp.example.com`.
  - `SMTP_PORT`: the port. The default is 587.
  - `SMTP_USERNAME` and `SMTP_PASSWORD`: the login for the SMTP server.
  - `GEARED_MAIL_FROM`: the sender, as an address (`login@example.com`) or a name and an address (`Geared <login@example.com>`). The default is `Geared <geared@localhost>`.

Without `SMTP_HOST`, production writes each email to the log, with the link. A person who can read the log can log in as the receiver of the email, so set `SMTP_HOST` on a shared server.

The two emails are the invitation and the login email:

- Each email has an HTML part and a plain text part with the same content. The HTML uses tables, inline styles and a system font, so Gmail, Apple Mail and classic Outlook show it correctly. It stays readable in dark mode.
- The logo comes from `/icon-192.png` on the Geared server. A reader who cannot open the server, for example outside your VPN, sees the email without the logo.
- The invitation names the admin who sent it. Replies go to that admin.
- Replies to a login email go to `GEARED_ADMIN_EMAIL`, when it is set.
- The subject of a login email has the time of the request in `GEARED_TIMEZONE`, for example "Log in to Geared (14:32 UTC)". Gmail then does not put two login emails in one thread, where a person can click an expired link.
- A magic link opens a page with a "Log in" button. A mail scanner that opens the link does not use it.

To make sure that the emails arrive:

1. Use a `GEARED_MAIL_FROM` address on a domain that you control.
2. Add SPF and DKIM records for your SMTP server on that domain. Gmail refuses mail that fails both.
3. Add a DMARC record.
4. Turn off click tracking and link rewriting on the SMTP server. They change the login links.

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

### What the Geared client adds

OpenTelemetry alone is enough to see a Claude Code session on the overview. A test from empty volumes with a captured Claude Code session (OpenTelemetry only, 3 prompts over 11 minutes) showed:

- On the overview: 1 interactive session, its spend, 3 prompts, the share of short prompts, the time that the agent waited for a person (median 6 min), 0.2 human hours and the work type of the session.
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

Until the first token exists, Geared accepts data without a token and keeps the `team.name` that the agent sends, so a single developer needs no token. After the first token exists, Geared refuses data without a valid token with status 401. This rule stays when you revoke all tokens.

The Geared client moves an event that gets a 401 to `~/.geared/failed`. Add the token to the hook commands on all machines before you make the first token.

Each agent sends the token in a different setting:

- **Claude Code:** `OTEL_EXPORTER_OTLP_HEADERS="Authorization=Bearer <token>"`.
- **Codex:** `headers = { "Authorization" = "Bearer <token>" }` in the two `otlp-http` exporters.
- **Gemini CLI:** `telemetry.otlpHeaders` in `~/.gemini/settings.json`.
- **Hooks:** `geared hook ... --token <token>`. The OpenCode plugin reads `GEARED_TOKEN`.

### Claude Code

To test with one session, set the variables only for that process:

```sh
CLAUDE_CODE_ENABLE_TELEMETRY=1 \
OTEL_METRICS_EXPORTER=otlp \
OTEL_LOGS_EXPORTER=otlp \
OTEL_LOG_TOOL_DETAILS=1 \
OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4000 \
OTEL_EXPORTER_OTLP_HEADERS="Authorization=Bearer <token>" \
claude
```

To send data from every session, add the same variables to the `env` block in `~/.claude/settings.json`. To link pull requests to sessions, run the install command from the setup page. It installs the Geared client and adds the hooks (see "Install and update the client"). For every machine in a company, put both blocks in `managed-settings.json`, with an org token or a team token. The admin page shows the blocks under "Roll out to many laptops", with the token that the admin made last. A person token puts the email of its person on the data of every machine.

Claude Code exports metrics every 60 seconds and events every 5 seconds. Set `OTEL_METRIC_EXPORT_INTERVAL=10000` to get metrics every 10 seconds.

`OTEL_LOG_TOOL_DETAILS=1` lets the permission report show Bash commands and suggest rules such as `Bash(git status *)`. Geared keeps only the command and its subcommand, for example `git status`, and removes the full command. The same variable gives the names of the skills of a person, a project or a plugin. Without it, Claude Code sends `custom_skill` instead of the name, and the toolset page counts these runs without a name.

### Codex

To test with one run:

```sh
codex \
  -c 'otel.log_user_prompt=false' \
  -c 'otel.log_agent_responses=false' \
  -c 'otel.log_guardian_assessments=false' \
  -c 'otel.log_sse_deltas=false' \
  -c 'otel.tool_result.max_bytes=0' \
  -c 'otel.trace_exporter="none"' \
  -c 'otel.exporter={ otlp-http = { endpoint = "http://localhost:4000/v1/logs", protocol = "binary", headers = { "Authorization" = "Bearer <token>" } } }' \
  -c 'otel.metrics_exporter={ otlp-http = { endpoint = "http://localhost:4000/v1/metrics", protocol = "binary", headers = { "Authorization" = "Bearer <token>" } } }'
```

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

## Pull request outcomes

The delivery page shows what happened to the pull requests that agents opened: merged, closed or open, the time to merge and the cost.

Geared links a session to a pull request in these ways:

- An agent hook. After each shell command, a PostToolUse hook in Claude Code or Codex calls the Geared client (`geared hook`). The client sends events to `POST /v1/hooks/batch`. Each event has its own repository, `HEAD` and team headers. The client sends only the pull request URL of `gh pr create` and the commit SHA of `git commit`. The command and its output stay on the machine. Geared keeps the URL, and the commit SHA with the repository. It drops the rest of the JSON. The setup page shows the hook next to the OpenTelemetry settings.
- The sync asks GitHub which pull requests contain each agent commit. This finds pull requests that a person opened from agent commits, also after a squash merge.

Geared writes nothing into commits or repositories. A commit that a person rewrites before the push, for example with a rebase, loses its link.

Claude Code does not pass `OTEL_*` variables to hooks, so the hook command has the token as `--token`. On a server without tokens, it has the team as `--team`. Without both, the team of a hook row comes from the OpenTelemetry rows of the same session.

### Human baseline

The delivery page shows agent pull requests next to human pull requests in the same repositories and the same range. A human pull request is a pull request that no agent session is linked to. Geared does not keep pull requests that bots open, for example Dependabot. A pull request from a machine without the agent hook counts as human.

The sync reads the pull request list of each repository that has agent pull requests. Each sync reads at most 3 list pages (300 pull requests) for each repository, and at most 30 human pull requests that were opened in the last 30 days. When a sync links a pull request to an agent session later, the pull request becomes an agent pull request.

For each pull request, the sync reads the pull request, its commits, reviews and files, and the check runs of its last 5 commits. That is about 10 requests for each pull request, so a sync makes at most about 330 baseline requests for each repository. Human pull requests that were open at the last read are read again, under the same cap of 30. A merged pull request is not read again after Geared has its signals.

A GitHub token allows 5,000 requests an hour.

The baseline has the same numbers for both groups: merge rate, time to merge, commits after open, reviews, time to first review and changes requested. The numbers show what happened, not why.

### Verification signals

- Test files: the share of pull requests that change a path with `test/`, `tests/`, `spec/`, `__tests__`, `_test.`, `.test.` or `_spec.`.
- CI failures: the share of pull requests with check runs where a run failed or timed out before the merge, on one of the last 5 commits. A cancelled run does not count, because a new push cancels the runs of the earlier commit.
- Rubber stamps: the share of approved pull requests with an approval and no review comments (no inline comments and no review text), or an approval at most 5 minutes after the last commit before it.

### Issue keys

Geared reads issue keys from the title, the body and the head branch of each pull request: Linear and Jira keys such as `ENG-123`, and GitHub references such as `#123`, `fixes #123` and `owner/repo#123`. A key in a branch can use small letters (`eng-123-fix`). A bare `#123` gets the repository of the pull request. The "Spend by issue" card shows the pull requests, the merged pull requests and the spend for each key. The cost of a session is split evenly across the keys of its pull requests.

### The Geared client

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
   - At `Stop` and `SessionEnd` in Claude Code and Codex, it adds the context sizes of the session, as `geared_context`. It reads them from the transcript of the agent (Claude Code) or the rollout file (Codex): for each MCP server, the number of tools that the agent lists and loads and their sizes in bytes, and for each skill, the size of its line in the skill list. It sends only names, counts and byte lengths. Each send has the totals of the session so far. The client sends no `geared_context` when it finds no line that it reads. See `docs/spikes/mcp-context-cost.md` for the rules.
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

#### Install and update the client

Install the client with Homebrew on macOS or Linux:

```sh
brew install geared-team/tap/geared-cli
geared install --server https://ingest.geared.team --token gt_...
```

Run `brew upgrade geared-cli` to get a new version. For a Homebrew install, the hook command is `<prefix>/bin/geared` (for example `/opt/homebrew/bin/geared`), so the hooks still work after `brew upgrade`.

Each Geared server also serves its own client, with no Homebrew and no GitHub login. The setup page shows the command with the token of the page:

```sh
curl -fsSL https://app.geared.team/install.sh | sh -s -- gt_...
```

1. `/install.sh` is a POSIX sh script with the URL of the server in it. It finds the OS (`uname -s`) and the CPU (`uname -m`).
2. It downloads `/client/geared-<target>` to `~/.local/bin/geared` and checks the SHA-256 from `latest.json`. The server puts the SHA-256 into the script.
3. It runs `geared install --server <url> --token <token>`. This command saves the server and the token in `~/.geared/config.json` (mode 0600) and adds the hooks above to `~/.claude/settings.json`. When `~/.codex` exists, it also adds the Codex hooks to `~/.codex/hooks.json`.
4. Restart Claude Code to load the hooks.

`geared install` keeps every other hook and key. It replaces only the hooks that run `geared hook`, so a second run gives the same file. The first run saves the old file as `settings.json.before-geared`. The hook command is the absolute path of the binary and `hook --agent <agent>`. It reads the server and the token from the config. The `--server` and `--token` flags of older installs still work.

For Claude Code, the command also sets the telemetry variables in the `env` block of `~/.claude/settings.json` (metrics and logs over OTLP to the server, with the token as a bearer header), so cost and tokens arrive with no other step. It keeps the other `env` keys. The new client also configures the Codex logs and metrics exporters in `~/.codex/config.toml`. Restart Codex to apply the settings. For older clients, follow step 2 on the setup page.

`geared update` reads `latest.json` from the latest GitHub release of geared-team/geared-cli. When that release is newer than its own, it downloads the file for this OS and CPU from that release, checks the SHA-256 and renames the file over the binary. It refuses an older release. It needs access to github.com: a machine without it runs the install command of its Geared server again. Clients before 0.3.0 update from `<server>/client/latest.json`. A Homebrew binary does not change: the command tells you to run `brew upgrade geared-cli`. `geared version` prints the Cargo version and the git commit of the build.

The server serves `/install.sh`, `/client/latest.json` and `/client/geared-<target>` without a login. The binaries hold no secret, and the token stays with the person. The server serves only the four names below, never a path from the URL:

- `geared-aarch64-apple-darwin` and `geared-x86_64-apple-darwin`, built on a macOS runner.
- `geared-x86_64-unknown-linux-musl` and `geared-aarch64-unknown-linux-musl`, static Linux binaries built with `cargo-zigbuild`.

On each version tag, the release workflow of [geared-team/geared-cli](https://github.com/geared-team/geared-cli) builds the four binaries and `latest.json` and puts them in a GitHub Release. The deploy job of Geared on a push to main and the "Image" workflow both run `.github/scripts/download-client.sh`. The script downloads them from the newest release, checks each SHA-256 and puts them in `priv/client` of the image. So a new client reaches the server with the next deploy. When the download or a check fails, the deploy goes on with no client, and the "Image" workflow stops. An image without them (a local `fly deploy`, a local `docker build` or a dev server) answers 404 on these routes, and the setup page shows the manual steps. To build the client from the source, run `cargo install --path .` in a clone of geared-team/geared-cli, then `geared install --server <url> --token <token>`.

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

## Deliveries

A delivery is a merged AI-assisted pull request: an agent created it, or it contains an agent commit. Its commit is the merge commit, which is the squash commit for a squash merge.

An agent commit pushed to the default branch without a pull request is not a delivery. Commits and pull requests are different units: five commits pushed directly would count five times, and the same commits in one pull request would count once. So Geared counts one unit, the pull request. Geared stores each commit without a pull request in `direct_deliveries` only so that it does not ask GitHub about that commit again.

### GitHub requests

On each sync, Geared asks GitHub for the pull requests of each agent commit that has no link yet (1 request for each commit). When the answer is empty and the commit is older than 7 days, Geared stores the commit in `direct_deliveries` and does not ask again. A younger commit is asked again on the next sync, because a person can still open a pull request for it.

The sync button on the delivery page and `mix geared.outcomes` read the commit links after the pull requests.

## Weekly digest, budgets and alerts

Open http://localhost:4000/settings to set a monthly budget in USD and a Slack incoming webhook for each team, and for all teams.

- **Weekly digest:** each Monday at 09:00 in the dashboard time zone (`GEARED_TIMEZONE`), Geared sends a digest to each webhook. The digest of a team goes to the webhook of that team. The webhook for all teams gets the digest of all teams. The digest has the Leverage and Cost sentences of the home page for the last 7 days. Each sentence shows the change from the 7 days before. The digest also has the top 3 trim findings and a link to the overview.
- **Budget alerts:** Geared sends an alert when the spend of a team in the current calendar month passes 80% and 100% of its budget. The month is in the dashboard time zone. Spend is the cost of all model requests, the same as on the home page. An alert goes to the webhook of its team, else to the webhook for all teams. A team without a webhook and without a webhook for all teams gets no alert.
- **No double sends:** a process checks every 5 minutes for a digest or alert that is due. Geared keeps each sent message in the `notify_sent` table, so a restart does not send a message again. If Geared was stopped on Monday at 09:00, it sends the digest of that week when it starts again. A failed Slack post is tried again 5 minutes later.
- **Slack errors:** Slack can refuse a webhook for good, for example with 404 `no_service` or 410 `channel_is_archived`. Geared then sends nothing more to that webhook, also no alerts of teams that use it. The settings page shows the error. Save a new webhook to send again. After a 429, Geared waits for the time in the `Retry-After` header. Other errors, such as a 5xx, are tried again 5 minutes later.
- **Test digest:** the "Send a test digest" button builds the digest and shows it on the page. It sends the digest to Slack only when the setting has a webhook, also after a Slack error. A test digest does not replace the weekly digest.
- **Plain text:** `mix geared.digest [--team NAME]` prints the digest. It sends nothing.

Geared accepts only webhook URLs that start with `https://hooks.slack.com/`. The page shows only the last 4 characters of a stored webhook. Geared keeps the webhooks out of the logs.

Geared encrypts each webhook before it writes it to Postgres:

- The cipher is AES-256-GCM from Erlang `:crypto`, with a new 12-byte nonce for each write.
- The key comes from `SECRET_KEY_BASE` through `Plug.Crypto.KeyGenerator`, with the salt `geared webhook v1`.
- The column holds base64 of a version byte, the nonce, the 16-byte tag and the ciphertext.

If `SECRET_KEY_BASE` changes or is lost, Geared cannot decrypt the stored webhooks. The settings page then shows an error for each webhook, and Geared sends nothing to it. Save each webhook again.

Older versions stored the webhooks as plain URLs. Geared still reads a plain URL, and it encrypts the URL on the next save of the setting. To encrypt all of them at once:

1. Run `mix geared.encrypt_webhooks`.
2. In a release, run `bin/geared rpc "Geared.Notify.encrypt_webhooks()"` while the server runs.

The task prints the number of webhooks that it encrypted. A second run encrypts nothing. Only an admin can open the settings page. On an install without people, everyone who can open Geared is an admin, so everyone can change the budgets and the webhooks.

## Skills

The toolset page (`/toolset?kind=skill`) shows which Claude Code skills people have installed, which skills they run, and how sessions with a skill compare with other sessions.

### Installed skills

At each `SessionStart`, the Geared client sends the names of the installed skills to your Geared server. It reads three places, as Claude Code does:

- **project:** each folder with a `SKILL.md` in `.claude/skills` of the session folder and of each parent folder up to the root of the git repository.
- **personal:** each folder with a `SKILL.md` in `~/.claude/skills`.
- **plugin:** the skills in the `skills` folder of each enabled Claude Code plugin, from the install folder in `~/.claude/plugins/installed_plugins.json`. Their name is `plugin:skill`, the name that Claude Code reports when the skill runs. A plugin skill has no folder name.

The name of a skill is the `name` in the front matter of its `SKILL.md`, else the folder name. This is the rule of the Claude Code skills documentation. Claude Code reports a slash command with the folder name and a Skill tool call with the front matter name. So the client also sends the folder name when it is different, and Geared counts both names as one skill. The same rule maps a skill name in the context sizes (`geared_context`) to the skill, so its context cost belongs to the skill also when the agent lists the skill under its folder name.

The rules:

- The client sends the name, the scope and the folder name. It never sends the content of a skill or the path of its folder.
- The client also sends `description_bytes`: the length in bytes of the `description` in the front matter, at most 100,000. It does not send the description text. When the front matter has no description, the client does not send the field.
- The client also sends `body_bytes`: the length in bytes of the text of `SKILL.md` after the front matter, at most 1,000,000. When the file has no front matter, the client counts the full file. The client does not send the text. When the text is empty, the client does not send the field.
- The client and the server keep at most 100 project and personal skills and 100 plugin skills for each session start, sorted by name. They remove control characters and keep at most 64 characters of each name. 64 characters is the limit of a skill name in the Agent Skills format.
- The client always sends the list, also when it is empty. So Geared can tell a person without skills from an older client.
- Older clients sent one hash of the skill names. Geared still accepts that form, and it does not count those sessions as installed skills. For the configuration fingerprint, which the rollout reach of Changes reads, Geared makes the same hash from the list. When a skill folder has another name in its front matter, or a skills folder has files that are not skills, the fingerprint changes once after the update of the client.
- The skills of Claude Code itself are not in the list. The page shows them as "Not in a list" when people run them.

### Skill runs

Claude Code reports a run of a skill in three ways. Geared reads all three and counts a session once for each skill:

- The `skill_activated` event, with `skill.name`. Claude Code sends it for the Skill tool and for a slash command.
- A `tool_result` of the Skill tool, with `skill_name` in `tool_parameters`. The key comes from the Claude Code monitoring documentation and from a real capture of Claude Code 2.1.332 in `test/support/fixtures/claude_skill_logs.json`.
- A prompt with `command_source` `custom` and a `command_name`, for a slash command. A command of `.claude/commands` has the same source, so a command counts only when a skill list has its name.

Without `OTEL_LOG_TOOL_DETAILS=1`, Claude Code sends a placeholder (`custom_skill`) instead of the name of a skill of a person, a project or a plugin. The page counts these runs as runs without a name. A slash command with the placeholder `custom` does not count, because it can be a command that is not a skill.

### The page

- **Adoption by team:** for each skill and team, the share of the active people of the team who ran the skill in the period, with a line of the weekly share over the last 8 weeks.
- **Installed and used:** for each skill, the people who have it installed and the people who ran it. A skill that people installed and nobody ran shows "Not used". Only people whose client sent a list count as installed. The page says how many of the active people did.
- **Installed overhead:** the agent puts one line for each installed skill in every request. The cost of a skill counts its line in each request that is not an overhead request, at the cache read price. The size of the line is `listed_bytes` from the context sizes of the session (`geared_context`, see "The Geared client"). A session without context sizes, or whose context sizes list no skill, uses `description_bytes` of its skill list. Claude Code cuts a description at 1,536 characters, so a Claude Code description counts at most 1,536 bytes. Codex cuts at other sizes, so its description counts whole.
- **Lifecycle:** for each skill, the first time Geared saw it, the week with the most people who ran it, and the last run, from the last 13 weeks.
- **Sessions with the skill against other sessions:** the interactive Claude Code sessions of the period that ran the skill, against the sessions of the same teams that did not. Each team of the other sessions has the weight of its share of the skill sessions. The page shows the difference in Leverage (deliveries per human hour) and Cost (spend per delivery) in percent, with a 90% band. A delivery is a merged pull request with the session as its first link, in the period. A metric needs 30 sessions and 10 deliveries on each side, else the page shows "Too few sessions". The sessions with a skill can have other tasks, so a difference is not a cause.
- **Skills of each person:** the installed skills, the runs and the installed skills without a run. Leads and admins see each person. A member sees only their own row.

## MCP servers

The toolset page (`/toolset?kind=mcp`) shows which MCP servers people have installed, which servers they use, how often the calls fail and how often the servers fail to connect.

- **Installed:** at each `SessionStart`, the Geared client for Claude Code sends the names of the MCP servers (see "The Geared client"). The servers in the context sizes (`geared_context`) of a turn end or a session end are a list too, for Claude Code and Codex, because the agent lists each of these servers to the model. So a server of a plugin or a claude.ai connector counts as installed. Codex has no list at the session start, so for Codex the context sizes are the only list. A person has a server installed when a list of the period, at most 13 weeks back from its end, names it. Only Claude Code and Codex send the lists, so a filter on another agent shows no installed server. Only people whose client sent the list count, and the page says how many people did.
- **Used:** a person used a server when a session of the person has a call of a tool `mcp__<server>__<tool>`. The calls of a tool in a session are the larger of the OpenTelemetry calls and the hook calls. The hooks send the tool name also without `OTEL_LOG_TOOL_DETAILS=1`. Claude Code sends one hook row for each call, so a call does not count two times. Codex calls MCP tools from the code of an `exec` call, so its hooks and its OpenTelemetry name the tool `exec`. Geared writes one hook row for each MCP tool in `mcp_tools` of the call, and these rows are the Codex MCP calls. The failures come from OpenTelemetry only. The MCP rows of an `exec` call have no sizes, because the sizes belong to the `exec` call. So "what fills the context" on `/context` does not show them: it counts only calls with a size.
- **Names:** Claude Code changes each character of a server name that is not a letter, a digit, `_` or `-` to `_` in the tool names. Codex also changes `-` to `_`. Geared compares the names with `-` as `_` on both sides, so `my-notes` of Claude Code and `my_notes` of Codex are one server, which the page shows as `my_notes`. Geared changes the other characters of the names of the lists the same way, so `claude.ai Granola` in a list is the server `claude_ai_Granola` of the calls. A name can then hold `__`: `Linear (prod)` becomes `Linear__prod_`. So the server of a tool is the longest listed name that the tool name starts with, and the part before the next `__` only when no listed name matches. A tool name gets its server part from this rule too, so `mcp__my-notes__search` and `mcp__my_notes__search` are one tool, `mcp__my_notes__search`. The server rows, the tool rows, the last use and the session and failure links group and compare this one name. A link with the server `my-notes` or the tool `mcp__my-notes__search` finds the same sessions. The toolset, the sessions links, the tool failures and the practices page use this one rule.
- **Not used:** a server that people installed and no person used. **Not in a list:** a server that people used and no list names, for example a server of a plugin.
- **Failed to connect:** Claude Code logs the OpenTelemetry event `mcp_server_connection` when a server connects, disconnects or fails to connect. The column counts the events with the status `failed` in the period, and shows the people of these sessions. A server that never connects has no calls, so it can have a row with 0 calls. Claude Code sends the server name only with `OTEL_LOG_TOOL_DETAILS=1`. The page counts the failures without a name apart. Geared keeps the error code and drops the error message, because the message is free text. Only Claude Code sends this event.
- **Last used:** the last hour with a call, from the 13 weeks before the end of the period. The tools table (`/toolset`) has the same column with the same rule.
- **Practices:** the practices page compares the sessions that used each MCP server with the sessions that have the server in a list and did not use it. It shows the delivery rate, the cost per change and the human time per delivery, with the same gate as the other rows: 30 sessions and 10 delivered changes on each side. A session without the server in a list is on neither side.
- **Context cost:** the tools of a server take space in every request. For each session with context sizes (`geared_context`), Geared counts `listed_bytes` and `loaded_bytes` of the server in each request of the period that is not an overhead request, at the cache read price of the model of the request. A tool that the agent lists by name only (`deferred`) counts its name. A loaded definition counts in every request, also in the requests before it loaded, because the context sizes do not say when it entered. So the loaded part is an upper bound. The column shows "–" for a server without context sizes. When no session of the period sent context sizes, the page says so.
- **Not used finding:** the toolset page says how many installed skills, MCP servers and plugins ran 0 times in the period, and what they cost in context: the line of each skill in every request (see "Skills") and the context cost of each server. A plugin counts only when Geared can see a use of it, and it has no cost of its own: its skills and MCP servers are in the counts. When no unused skill or server has a size, the finding says that the cost is not known. The home findings and the digest show it only when the skills and the servers cost $1 or more together, as the other cost findings. "Not used" means that nobody used the server, the same rule as for skills.

## Plugins

The toolset page (`/toolset?kind=plugin`) shows which Claude Code plugins people have installed and which plugins they use.

- **Installed:** at each `SessionStart`, the Geared client for Claude Code sends the plugins that `enabledPlugins` turns on, as `name@marketplace` (see "The Geared client"). A person has a plugin installed when a list of the period, at most 13 weeks back from its end, names it. Only Claude Code sends this list. Codex, Gemini CLI, Cursor and OpenCode send no plugin list. Only people whose client sent the list count, and the page says how many people did.
- **Used:** the data does not name the plugin of a skill run or a tool call, so Geared links them by name. A person used a plugin when a skill of the plugin ran, which Claude Code names `plugin:skill`, or when a tool of an MCP server of the plugin had a call, which Claude Code names `mcp__plugin_<plugin>_<server>__<tool>`. The plugin name is the part of the plugin key before `@`. When two plugin names match, the longest name wins. A plugin whose own name differs from its key does not match. The skill names need `OTEL_LOG_TOOL_DETAILS=1` (see "Skill runs").
- **Not used:** a plugin that people installed and no person used. The badge shows only for a plugin that Geared can see: a plugin with a skill in a skill list, an MCP server in a list of MCP servers, or a use in the last 13 weeks. **Not seen:** a plugin with none of these. A plugin with only commands, agents or hooks is always "Not seen", because the data does not link these to the plugin.
- **Last used:** the last hour with a use, from the 13 weeks before the end of the period.

## Subagents

The toolset page (`/toolset?kind=subagent`) shows the spend of each type of subagent.

- **Type:** the type of the subagent requests in OpenTelemetry, for example `Explore`. A custom agent has its own row when Claude Code sends its name in `agent.name`, as 2.1.335 does. Requests that say only `custom` share the row `custom`.
- **Spend, requests and tokens:** the requests of the subagent thread. **Share of session spend:** the spend of the type, divided by the whole spend of the sessions that used it.
- **Runs:** the starts of the type in the `SubagentStart` hook. **Cost per run:** the spend of the type in the sessions that sent this hook, divided by the runs. A session without the hook stays out of the cost per run.
- **Cache read share:** the cache read tokens of all input tokens.
- A number of sessions opens the sessions that used the type.

## Interactive and autonomous sessions

Geared marks each session as interactive (a person works in it) or autonomous (an agent runs alone, for example `claude -p`, `codex exec`, an Agent SDK app or a CI job). One function, `Geared.Analytics.Modes.classify/1`, applies the rule in this order:

1. A person acted in the session: the session is interactive. Claude Code measured human active time (`active_time` of type `user`), or a person answered a permission prompt by hand.
2. The agent says that it runs without its terminal UI: the session is autonomous.
   - Claude Code sends `query_source` `sdk` on each model request from `claude -p` and the Agent SDK. The terminal UI sends `repl_main_thread`.
   - Codex sends `originator` and `service.name` `codex_exec` from `codex exec`. The terminal UI sends `codex-tui` and `codex_cli_rs`.
   - Cursor sends `is_background_agent` `true` in its session hooks for a background agent.
3. Without a signal, the session is interactive.

Geared reads the mode from the stored attributes, so the rule also works for rows that arrived earlier. The signals come from real captures of Claude Code 2.1.332 and Codex 0.171.0 in `test/support/fixtures`.

Limits:

- `terminal.type` does not show the mode. `claude -p` sends the type of the terminal that started it.
- Hook rows have no mode signal, except the Cursor background agent. A Cursor, OpenCode or Gemini CLI session is interactive, unless an OpenTelemetry marker or the Cursor flag says otherwise.
- A person who types into an Agent SDK app, with no human active time and no approvals by hand, shows as autonomous.
- Geared does not use the number of prompts. A Codex terminal session can start an internal thread with its own prompt, and a script can send many prompts.

Human attention counts only interactive sessions: the prompts, the short prompts, the waits, the agent hours and the human hours. A script that sends prompts to `claude -p` does not add human prompts.

Leverage counts only the merged changes of interactive sessions. An autonomous session has no human time, so its changes would make Leverage too high. The Leverage sentence names the changes of autonomous sessions apart. The overview and the person page show the sessions, the spend and the merged changes of each mode.

## Per-person numbers

Admins and leads see the numbers of every person. A member sees only their own person numbers, and the org totals. Without teams, the person page compares a person with the median of everyone. With teams, it compares them with the median of their team.

### Definitions

The numbers of a person have the same definitions as the numbers of a team (see "Deliveries"). One function, `Geared.Analytics.Overview.by_person/1`, computes them with the same queries as the team numbers. The person page reads the same rows, so the people table and the person page never disagree.

- **Leverage:** the deliveries of the interactive sessions of the person, divided by their human hours.
- **Cost:** the spend of the person, divided by their deliveries.
- The person of a delivery is the person of its session: the `user.email` of OpenTelemetry, else the account ID, else the email of the hook rows (Cursor).
- The human hours of a person are the union of the human intervals of all their sessions, as for a team (see "Supervision load").

The people of a team add up to the team for deliveries, human hours and spend. A person who works for two teams counts in each team, and once in the total. A ratio does not add up: the Leverage of a team is not the mean of the Leverage of its people. For example, 2 changes in 2 h and 1 change in 30 min give a mean of 1.5 per hour, but the team has 3 changes in 2.5 h, 1.2 per hour.

### Small samples and changes

A count of n deliveries has a relative error of about 1/√n: about 70% for 2 deliveries, 32% for 10 deliveries and 16% for 40 deliveries. So a ratio from a small base gets a "low confidence" label with its count: in the answers, in the people table, as a ring on the map and as a hollow point on the weekly charts. The threshold is in `config :geared, :low_confidence`, with a version:

- **Leverage:** fewer than 10 deliveries of interactive sessions, or fewer than 10 human hours.
- **Cost per change:** fewer than 10 deliveries.

The change from the previous period shows only when the data covers the whole previous period. A rate, such as the tool failure rate, changes in percentage points. Other values change in percent. The color says better (green) or worse (red), from the direction of the metric, and the text says the same word. A neutral metric, such as spend, has no color. A change is gray and says "within noise" when either period is low confidence. On the overview, the person page and the digest, a change is also within noise when its 95% interval includes 0. The interval comes from 1,000 bootstrap samples of the days of both periods, and each day keeps its deliveries, human hours and spend together. The people table uses only the count rule.

`GearedWeb.Metrics` defines each shared metric once: its name, its base, its formatter, its direction and whether it is a rate. A ratio with a base of 0 shows "–".

### The adoption page

- **Table:** one row for each person, with the adoption stage and small bars for the human time and the delivered changes. Each column sorts, and the table opens in name order, so the page does not open on a rank. A row "No person in the data" has the sessions without a person, so the rows add up to the org.
- **Charts:** the active people per week and the adoption stages, and the numbers by team when teams exist.

### The person page

- **Weekly line:** changes per human hour for each of the last 8 weeks of 7 days, as one line.
- **Agent profile:** the agents and models, with their share of the sessions and of the spend. The MCP servers, the slash commands and the subagent types. The permission mode of the human turns, and the share of approvals that a rule gave.

Limits:

- A session that uses two models counts for each model, so the shares of sessions can add up to more than 100%.
- An MCP server comes from the tool name `mcp__<server>__<tool>` that Claude Code sends. A tool of another agent without this name is not an MCP tool.
- Claude Code sends the name of a built-in slash command. It sends `custom` or `mcp` for the commands of a project or an MCP server, so all of these count as one command each.
- The permission mode comes from the hook prompt. A session without the hook has no mode.

## Habit and supervision load

### Active days and habit

An active day is a local date with at least one human prompt in an interactive session or one permission prompt that the person answered by hand. A human prompt follows the rules of human time: a hook prompt with the origin `human`, or the OpenTelemetry prompts of a session without hook prompt IDs. Agent work alone does not count, for example a model request, a Stop while a background task runs, a task notification or an autonomous session. The "Active days" column of the adoption page uses this rule.

The adoption page shows the habit of each team in the 28 local days that end today. 28 days have 20 weekdays. Each person gets a band from their active days in these 28 days:

- Tried: 1 day.
- Occasional: 2 to 7 days.
- Regular: 8 to 15 days.
- Daily: 16 days or more, 80% of the weekdays.

For each team, the page shows how many people are in each band, and the coverage: the people on the team roster in the regular or daily band, divided by the people on the roster. The roster is the members of the team on the admin page. A team without members shows "No roster". The band of a person counts all their active days that the page shows: with a team filter, or for a lead, only the days in those teams. A person counts for each team that they worked for.

The bands count the people with an active day for the team. The coverage counts the roster. A cell shows its numbers for any number of people.

### Supervision load

The supervision load shows how much agent work each person watches over. These are signals to talk about with the person. Only interactive sessions count, so a nightly CI run does not flag a person. Days and hours are in the dashboard time zone.

- **Parallel sessions:** for each day, the highest number of sessions in a turn at the same time for at least one minute. Geared shows the median and the highest of these daily peaks. The minute keeps out short internal threads, such as the one that the Codex terminal UI starts next to each session.
- **Agent hours:** the time that at least one session of the person was in a turn. A turn starts at a human prompt and ends at the Stop hook, or at the last event before the next human prompt. Geared cuts a turn at midnight.
- **Human hours:** the human segments of the turns, merged over the parallel sessions of the person (see "Human hours"). The keyboard time that Claude Code measures is a detail next to it.
- **Agents waiting:** the time from the end of a turn to the human action that answers it, for waits of 15 minutes or less (see "Human hours").
- **Short prompts and approvals by hand:** for each agent hour.
- **After hours:** sessions that started before 8:00 or from 19:00, or on a Saturday or Sunday.
- **Long days:** days with more than 10 agent hours.

The adoption page has one row for each person, under a total row for each team. The person page shows the period and each of the last 8 weeks. A week ends at local midnight.

The Codex terminal UI starts an internal thread with its own conversation ID and no marker. That thread counts as one more interactive session in the session and after-hours counts.

### Human hours

A human hour is time when an agent needed a person, plus a short time of attention after each human action. `Geared.Analytics.Timing` has the rules, and every page reads the same rules:

- **Human actions:** the prompt of a turn when a person started it, the decisions by hand and the interrupts inside the turn. A prompt that an agent started is not a human action: a subagent hand-back, a message from another session, a task notification, or a prompt after a turn that ended with a session cron.
- **Agent running:** from the first human action of a turn to the end of the turn, but only until 15 minutes after the last human action in the turn. A turn of 45 minutes without input after its prompt gives 15 minutes.
- **Wait:** from the end of a turn to the human action that answers it: the next prompt when a person started it, or the end of the session, whichever comes first. A wait of 15 minutes or less counts in full. A longer wait is time away and adds nothing. A wait before a prompt that an agent started has no answer, so it adds nothing.
- **Union:** the human time of a person is the union of these segments over all their sessions, so it can never be more than the wall-clock time. The human time of a team is the sum over its people.

Both rules use the same limit of 15 minutes: a person counts as present for at most 15 minutes without an action. The limit is the same as the WakaTime default. No study validates it, so the home page and the attention page also show the human hours with a limit of 5 and of 30 minutes, from the same turn rows. The home page also shows the changes per human hour with each limit. The band loads after the page. Claude Code sends an `idle_prompt` notification after about 60 seconds without typing. The attention page shows the share of the counted waits of Claude Code sessions with hooks that had this notification.

The session end closes the last wait for Claude Code, Codex, Cursor and Gemini CLI, when it comes within 15 minutes. Codex also ends a session after 30 minutes idle, so that end adds nothing. The wait includes the review of the agent output, because no hook shows when the review stops.

The session timeline shows a Human time lane: the union of Agent running and the counted waits. Its bars add up to the human time of the session.

Limits:

- A prompt after a turn that ended with a session cron counts as started by the agent, because the cron can have started it. With a cron that stays scheduled, every later prompt of the session is agent-started, so the session loses its waits and the in-turn time of those prompts. The turn classes use the same rule.
- An interrupt or a decision by hand is the only evidence that a person is present inside a turn. A person who watches a long turn without acting counts for 15 minutes after the last action.
- The even split of an instant across parallel sessions is a guess.

Planned work, not built yet:

- **Approving:** a node of its own above Agent running. Geared already measures the wait of each permission prompt: from the `PermissionRequest` hook to the decision by hand of the same session and tool (`Geared.Analytics.Permissions.waits/1`). The flow does not use it yet. A real capture of a Claude Code session with `PermissionRequest` and a hand `tool_decision` must first confirm the order and the gap. Until then, approval time stays in Agent running, and the page shows the count of approvals by hand and the measured wait.
- **Traces:** the Claude Code span `claude_code.tool.blocked_on_user` gives the approval wait directly. Geared does not accept `/v1/traces` yet, and the span needs the same capture first.

## Turn classes

The turn classes split the waits in the flow of the human hours on the attention page into Steering, Relaying and Other. They also give the relay share on the practices page. This is a description, not a score. No study validates these rules yet.

The client computes fixed features of each prompt on the machine and sends no text (see "The Geared client"). Geared adds what it knows about the turn:

- The end of the turn before.
- Decisions by hand, also plan decisions.
- Interrupts, the permission mode and permission waits.

Then one rule table, `Geared.Analytics.TurnClasses`, gives each human turn one class. Geared classifies when a page reads the turns, so a change of the rules applies to all history at once. The labels page shows the version of the rules. This is version 2. Version 2 has the same rules as version 1 and adds the labels (see "Labels"). `TurnClasses.classify/2` keeps the rules of each version, so version 1 gives the same classes when a later version changes a rule. The first rule that matches gives the class:

1. **Agent-started** (excluded): an agent started the prompt (origin `agent`, `cross_session` or `task`), or the turn before ended with a session cron.
2. **Housekeeping** (neutral): a built-in slash command such as `compact`, `clear`, `context`, `model` or `exit`.
3. **Plan** (steering): the prompt is in plan mode, or the turn before left plan mode through `exit_plan_mode` or a plan approval by hand.
4. **Correction** (steering): the turn before was interrupted or had a rejection by hand. The prompt has own text that is not an acknowledgement and not mostly a paste.
5. **Answer** (steering): the turn before ended with a question. The prompt has 1 to 99 characters of own text and is not mostly a paste.
6. **Error paste** (relay, id `failure_report`): a stack trace in a marked paste that is most of the prompt, with less than 100 characters of own text.
7. **Continue** (relay): an acknowledgement such as "continue" or "yes" with no paste, after a completed turn that did not end with a question. The permission mode must be known, because a short "yes" in plan mode is plan review.
8. **Retry** (relay): an acknowledgement such as "try again" with no paste.
9. **Instruct** (steering): 20 or more characters of own text.
10. **Unclassified** (neutral): no rule matched.

The rules of a turn end:

- Claude Code reports a failed turn with `StopFailure`. Only OpenTelemetry events count toward API error totals.
- Claude Code reports an interruption with `Interrupt`. A system or session stop does not count as human activity. An explicit interruption takes precedence over tool cancellations.
- A turn is interrupted after a Codex `Interrupt`, a Cursor `stop` with the status `aborted`, or a tool failure by interrupt.
- Claude Code runs no Stop hook after an interrupt. So a Claude Code turn with no turn end, no API error and a next prompt is interrupted. This rule applies only in a session with at least one turn end, because then the Stop hook runs.
- A turn is completed after a turn end with no running task.
- Else Geared does not know the end.

Limits:

- A turn without a feature that a rule needs is unclassified, never a wrong class. Turns from older clients and from OpenTelemetry alone are unclassified.
- A prompt of 10 lines or more without paste markers has an estimated paste. Its own length is then the whole prompt, and its paste ratio is a guess. So it is never an Error paste or an Instruct, and it is often unclassified. This applies to all agents, also to a long typed prompt in Claude Code.
- Codex sends no last message on `Stop`, so a Codex "yes" is never a Continue.
- Cursor and Gemini CLI send no permission mode. Their acknowledgements are never a Continue, and their plan turns count as Instruct.
- Echo (a paste of the agent output) needs a similarity to the agent output, which the client does not compute yet. The report planned Echo for version 2, but versions 1 and 2 have no Echo class, so a paste of a stack trace that the agent showed counts as an error paste.
- Geared has no capture of a plan approval decision (`ExitPlanMode`), of a cron that starts a prompt, or of `permission_mode_changed`. These rules follow the agent documentation.
- A hand-back of a subagent or a task notification is not a turn. The page counts these prompts apart, as agent-started prompts inside turns.

Rules for the shares:

- A team cell shows its shares for any count of turns. Below 50 human turns (`config :geared, :min_turns`), the cell has a low confidence label with the count. A share from fewer turns changes too much from week to week. The number of people does not matter.
- The page shows no class mix of a person and no order by a class.

### Labels

No study validates the rules, so a person can label some of their own turns on the page `/labels`. This is optional.

- The page lists the last 40 turns of the person in the last 14 days, with what Geared knows of each turn: the own text length, the paste ratio, the short reply, the structure flags, the command, the plan mode and the turn before. Geared has no text of a prompt.
- The person selects the class that they meant and saves it. Only then does the page show the class of the rules, so the rules do not steer the label.
- A person can label only their own turns. Geared finds them in `session_turns` by the email of the login, also when the person sends a forged session or time. A session whose person is an account ID and not an email cannot get labels.
- `turn_labels` stores the session, the start of the turn, the person, the label, the class of the rules and the version of the rules. A second label of a turn replaces the first. "Delete my labels" deletes all labels of the person.
- The page compares the labels of version 2 with the rules for the teams of the viewer, for the turns of the last 90 days. It shows each class of the rules with the number of labels and the share with the same class. A class needs 50 labels, else it shows "Fewer than 50 labels". The page shows no total and no person.

## Explore charts

Select a chart under Explore on Home, Delivery, Attention, Spend, Context, Toolset or a person page. Select a tab to change the view. The X label identifies the horizontal axis. The Y label identifies the vertical axis.

Move the pointer over a mark or use the keyboard to read its values. On a touch screen, tap a linked mark once to see the values. Tap it again to open the link. Press Escape to close the tooltip. With no tooltip open, press Escape to return to the section with the date and team filters.

On Adoption, select **Show outcomes and comparison charts**. Only leads and admins can compare people. The weekly charts show up to eight weeks. An asterisk marks a partial week. The totals use the full selected period.

Spend per merge divides all priced spend by the number of merged agent pull requests. Merges per human hour uses only interactive merges. The session time chart counts overlapping sessions separately. It estimates time from the intervals between events.

## Flow charts

Geared follows the spend, the agent pull requests and the human hours of a period from start to end. The attention flow is a Sankey chart (`GearedWeb.Viz.sankey/1`). Every flow goes through every column, so each column adds up to the total. A flow that ends early goes on through a light "carry" node, for example "Not merged". The chart has a table view with the values.

### Where the spend goes

Geared splits all spend of the period in dollars (`Geared.Analytics.CostFlow`) by:

1. The work type (code, research, operations, reading or chat), the team and the agent. A split by thread is not there, because it made the query about twice as slow (see `docs/rollups.md`).
2. The outcome of the main session: merged, pull request open or not synced, pull request closed, a commit without a pull request, code with no commit, or other work with no commit. The cost of a session is split evenly across its pull requests.

"Spend that never reached main" is the waste. Waste needs the intent to write code:

- A code session with no commit. A session is code when it committed or edited files.
- A pull request closed without a merge.

A merged pull request is not waste. A research, operations, reading or chat session without a commit is not waste. Each waste step links to the page `/waste`, which lists the sessions of that step for the same period and filters, the largest first.

### Path of the agent pull requests

The delivery page follows the agent pull requests of the period (`Geared.Analytics.SlipFlow`). A pull request counts when one of its links is in the period.

1. Agent pull requests.
2. First pass (no commit after the pull request opened), follow-up commits, or not known.
3. Merged, closed, or open (also not synced).

Each step opens its pull requests in the pull request table.

### Attention flow

The attention page (`/attention`) follows the human hours of the period (`Geared.Analytics.AttentionFlow`). The unit is the human hour of the overview at every column, so the first column is the same number as the human hours of the Leverage answer.

1. Human hours: for each person, the time with at least one human segment, added over the people (see "Human hours"). The flow and the overview read the same segments, so the first column is always the human hours of the overview.
2. Activity:
   - Agent running: the time inside a turn, until 15 minutes after the last human action in the turn. A person can leave the desk during a turn, so this value can still be too high. The page also shows the in-turn time without the limit, as an upper bound.
   - Steering, Relaying or Other: the wait after a turn, up to 15 minutes, goes to the human action that ends it, by the group of the class of the next prompt (see "Turn classes"). Other is a neutral class, or a wait that the end of the session closes. A wait whose prompt is after the end of the period gets the class of that prompt. The wait includes the time that the person reads and checks the agent output, because no hook shows when the review stops. Relaying comes from the shape of the prompt, so it is a heuristic.
   - Approving: the wait for a permission decision is inside a turn. So this time stays in Agent running, and the page shows the count of approvals by hand and the measured wait (`Geared.Analytics.Permissions.waits/1`). Every page reads this count from the permission decisions, the same source as `/permissions`.
3. Session: delivered (a merged agent pull request of the session or its Codex threads, at any time), committed only, or no commit.

The priority rule for parallel sessions: at each instant of the human time of a person, the activity is the highest of Steering, Relaying, Other and Agent running, in this order. The instant goes to the sessions with that activity, split evenly. So no hour counts twice. The even split of a tie is a guess.

Above the chart, the page shows the human hours with a limit of 5 and of 30 minutes, Agent running without the limit, and the share of the counted Claude Code waits with an `idle_prompt` notification.

Autonomous sessions use no human hours, so they are not in the flow. A line above the chart gives their agent hours and their deliveries.

Minimums: the flow shows its values for any count of turns. Below 50 human turns, as for the turn classes, the flow has a low confidence label with the count. The page is for teams only. It has no view for one person.

### Session anatomy

The session page shows the whole session on one time axis (`Geared.Analytics.SessionAnatomy`). Each lane is one kind of activity:

- **Steering, Relaying and Other:** the waits before the next human action, by the class of the next prompt. A wait that the end of the session closes is Other.
- **Agent running:** the time inside a turn until 15 minutes after the last human action. The rest of the turn shows as a faint bar: the upper bound, which is not counted.
- **Approvals:** the decisions by hand, as markers at the decision. The tooltip has the wait from the `PermissionRequest` hook, when the prompt has one.
- **Subagents:** each subagent from its start to its stop, and each Codex thread of the session.
- **Tool calls:** one lane for each of the 6 most used tools and one for the others. A call runs from its end minus its duration to its end.
- **Commits and pull requests:** each commit with its short SHA, and the link, the merge and the close of each pull request. A fact after the end of the session shows below the chart with its date.

The human lanes come from the same human segments as the human hours, so their sum is the human time of the session. The axis fits the whole session, and a bar is at least 2 px wide. Marks of one lane that would touch on the screen merge into one mark, and its tooltip gives the count. Every mark has a tooltip, and the table view lists every mark with its start and duration. The page follows the access rules of the session page: a member sees only their own sessions.

## Cost charts

Three charts answer where the money goes, what it buys and when the agents run. Each chart has hover tooltips or a table view.

### Spend that never reached main

The delivery page shows the waste in one line (`GearedWeb.CostViz.waste/1`): the spend of code sessions with no commit and of closed pull requests, with its share of all spend (see "Where the spend goes"). The line links to the `/waste` list of its sessions.

### Budget burn-up

The spend page shows the spend of the current calendar month against the budget (`Geared.Analytics.Burn`). The month and its days are in the dashboard time zone, as for the budget alerts.

- The budget is the setting of the one team of the view, or the setting for all teams. A view of some teams, but not all, has no budget. The budget covers all agents, so this chart ignores the agent filter.
- A week is 7 full days that end before today. The history starts on the first day with spend. With fewer than 2 full weeks of history, the card shows no forecast and the number of days it has.
- Forecast for the month end: Geared builds the rest of the month 1,000 times from whole weeks, drawn at random from the last 8 full weeks. A part of a week at the end takes the matching days of one more drawn week. The median is the forecast, and the 10th to 90th percentiles are the band. A fixed seed gives the same forecast for the same data.
- Public holidays: the settings page has one holiday region for the install, a country and an optional state from `dayoff`. A drawn holiday on a normal day takes the median of the normal days of its weekday. A drawn normal day on a holiday takes the median of the past holidays. Without a region, all days are normal.
- The card says what a typical week costs: the median of the drawn weeks, from the 10th to the 90th percentile.
- Next month and next quarter: a least squares line through the last 8 to 12 weekly totals. The band adds the 10th and the 90th percentile of the distances of the weeks from the line, once for each week of the period. The next quarter is the calendar quarter after the current one. With fewer than 8 full weeks, the card says how many more weeks it needs.
- A day is far above normal when its spend is more than twice the median of the 14 days before it, and more than that median plus 3 times the median absolute deviation of those days. A day after 14 days with a median of zero is not marked. An orange dot marks such a day.

## Practices

The practices page (`/practices`) shows which ways of working go with more delivered changes or a lower cost. Only admins and leads can open it. The unit is a session, not a team week, so one team or a new install gets an answer (`Geared.Analytics.SessionDrivers`).

- **Comparisons:** each practice, each skill that a session ran and each MCP server that a session used. A comparison puts the sessions with it against the sessions without it.
- **Practices:** plan mode, subagents, a skill, an MCP server, parallel sessions, and three bands of the median prompt length of the session: short (under 100 characters), medium (100 to 499) and long (500 or more). A band compares its sessions with the sessions of the other two bands.
- **Parallel sessions:** an engaged span of the session overlaps an engaged span of another main session of the same person (`Geared.Analytics.Practices`).
- **Missing signal:** a session without the signal of a practice is on neither side, so a missing signal is not "without". For an MCP server, the sessions without it are the sessions that have the server in a list and did not use it.
- **Work type:** the sessions without the practice count with the work type mix of the sessions with it, because some practices go with some tasks, for example plan mode with code.
- **Metrics:** the delivery rate, the cost per delivered change and the human time per delivery.
- **Gate and interval:** values and counts always show. An effect needs 30 sessions and 10 delivered changes on each side. The interval is 95%.

People choose a practice for some tasks and not for others, and the work type catches only part of that. So a difference is a correlation, not a cause.

## Changes: before and after

The changes page answers the question "did the change help?". Examples: "we switched the default model to Opus 5.5 on the 3rd", "we rolled out CLAUDE.md v2", "team Platform started using the review skill".

A change has a date and time, a title, an optional note and a scope. The scope is all teams or one team. A change can also name one repository, but the repository is only a label: the numbers cover the whole team. Enter the time in the dashboard time zone (`GEARED_TIMEZONE`).

Who can do what:

- **admin and lead:** add, edit and remove changes, for all teams or for any team.
- **member:** reads the changes.

Everybody sees the changes for all teams and the changes of their own teams. The comparison of a change for all teams covers only the teams of the person.

### The comparison

Geared compares two windows of the same length: the days before the change and the days after it. Choose 7, 14 or 28 days. The default is 14 days. The numbers come from the same functions as the other pages:

- Leverage and Cost, from the overview totals.
- Cost per session and active people.
- Time to merge and commits after open, for agent and for human pull requests.

Each row shows the value before, the value after, the change and the sample size of each window. A share changes in percentage points. The other numbers change in percent.

Rules:

- **Cut at now:** the after window never goes past now. When the after window is not complete, the before window gets the same length, and the page says how many days the windows cover.
- **Full data:** when the data does not cover the whole before window, the page shows no comparison. The home page uses the same rule.
- **One verdict for each metric:** the values, the samples and the change always show, in gray. The rows of Leverage and Cost also show the effect by week (see "Change impact by week"), with its 95% band and the same verdict as the status line. When the band includes 0, the verdict is "within noise". The other rows have no band, so they have no verdict.
- **Teams off:** when the org has no teams, every change is for the whole org. The numbers and the labels do not use the team of the change, and the page says that teams are off.
- **Overlap:** when another change falls inside the windows, the page shows a warning. Two changes overlap when one of them is for all teams, or when both are for the same team.

The comparison shows what changed in the same period. It does not show that the change caused it.

### Change impact by week

Below the comparison, the page shows the weekly Leverage and Cost of the team of the change against a comparison group: a difference in differences. Without enough comparison teams, the page compares the team with its own weeks before the change. Each metric has its own chart, and the card says which method each metric uses.

- **Weeks:** 7-day weeks from the time of the change, at most 6 before and 6 after it. Only complete weeks count. A week after the change must end before now, and a week before it must start after the first data.
- **Teams with the change:** the team of the change. For a change for all teams, all the team weeks that you may see.
- **Comparison teams:** the other teams that you may see, without the teams that have their own change in these weeks. A lead gets no numbers of a team outside their teams. A change for all teams has no comparison teams.
- **Team weeks:** the numbers of each team in each week come from the same rules as the overview (`Geared.Analytics.TeamWeeks`).
- **Comparison:** each of the four groups (with and without the change, before and after) needs 3 team weeks with a value, and the comparison group needs 2 teams. The effect is the change of the mean of the team with the change from before to after, minus the same change of the comparison teams. The chart shows the comparison teams moved to the same level before the change.
- **Own history:** when the comparison does not have enough data, the teams with the change need values in 3 calendar weeks before and 3 after. For each team, the page takes its mean after minus its mean before. The effect is the average over the teams, weighted by their team weeks with a value. So the mix of teams in each week cannot move the effect. The bootstrap draws the weeks again within each team. The chart shows the mean before and the mean after as two dashed lines.
- **Band:** the 2.5% and 97.5% quantiles of the effect over 2,000 bootstrap samples. Each sample draws the team weeks of each group again, with replacement. The seed is fixed, so the band is the same at each load.
- **Not enough data:** below these sizes, one team week can move the effect by its whole value.

Limits: the comparison assumes that both groups would move in parallel without the change. The own history also includes everything else that changed in the same weeks, such as the season, team changes or other changes. So it is weaker evidence than a comparison. The weeks of one team are not independent, so the band is too narrow when a team has a trend of its own. Another change in the same weeks shows a warning.

## Savings estimates

The context page estimates in dollars what four changes would have saved in the period. Each estimate shows its rule, its assumptions and the sessions behind it. A trim finding shows "about $X in this period" when an estimate applies, with a link to the rule on the context page.

Geared prices tokens at the list prices in `config :geared, :model_prices`, scaled by the cost that the agent reported for each request. A request on a model without a list price gets no estimate.

- **Small work on expensive models:** a session is small when it has at most 20,000 output tokens and 15 tool calls, and lasts at most 20 minutes. Geared prices the same tokens on the cheaper model in `config :geared, :cheaper_models`, for example `claude-opus-5-5` to `claude-sonnet-5-5`. A model without an entry has no cheaper alternative. The cheaper model can need more turns, so the estimate is an upper bound.
- **A new session after a long context:** when the context of a request passes 200,000 tokens, Geared assumes that the person starts a new session after that request. The new session has 50,000 tokens: 45,000 for the system prompt, tools and project files, and a 5,000-token summary. Each later request reads less context again, at the cache read price. The cost to write the new context and the summary comes off. Geared counts one new session only, so the estimate is low for very long sessions. The limit of 200,000 tokens is 4 times the context of a new session. In the cost by age table of the demo data, the context per request passes 200,000 tokens after 1 to 2 hours, and the cost per request grows with it. Models with a context window of 1,000,000 tokens often pass the limit early: in local Claude Code transcripts, the median request reads 327,000 tokens. On those models, the estimate is large.
- **Skills that stay in the context:** Geared cannot tell if a session used a skill. So this estimate is the cost to carry each loaded skill through the later requests of its session. The size of a skill is the length of its skill text (`body_bytes`) in the skill list of the session, from the Geared client. Claude Code reports only the size of the Skill tool result, which is a short line: in local transcripts, the median Skill tool result has 118 characters and the median skill text has 5,030 characters. Without a skill list, the result size counts only when it is larger than 1,000 bytes, because some agents put the skill text in the result. Else the load has no estimate.
- **Large tool outputs:** an output of 40 KB (10,000 tokens) or more is large. Geared assumes that a subagent reads the output and returns a 2,000-token answer. The estimate is the cost to carry the rest through the later requests of the session.

A skill or a tool output stays in the context for each later request that has at least the context of the first request after it. A request with a smaller context is a subagent or a session after compaction. No request carries more tokens than its cache reads. Claude Code sends the requests of a subagent with the session ID of the parent. When a subagent reads a large output, the main requests after it also count as carrying it, so the estimate can be high.

The rules overlap: a request in a long session can also carry a skill. Do not add the estimates of the rules. The total on the context page counts each request once, at its largest estimate.

The thresholds come from local Claude Code transcripts: the median session has 2,500 output tokens and 7 tool calls, and the median first request has 48,000 tokens of context.

## Demo data

`priv/repo/demo_seeds.exs` is a development tool. Geared shows only real telemetry. The script generates 28 complete UTC days through yesterday for 4 teams and 22 people. Each person starts on the first workday. One person is on call each day. About 15% of the sessions are autonomous. One person runs 4 to 6 sessions in parallel, one person works in the evening and on weekends, and some people stopped two weeks ago. A seat is idle only after 30 days without use, so their seats still count as active. The data also has three changes. Platform switches its main Claude Code requests to Sonnet 5.5 after the change 12 days ago. Growth starts to use a review skill 6 days ago, and opens more pull requests. A CI change for growth has no effect and shows the overlap warning. It also makes sessions for each savings rule: small sessions on Opus, very long sessions, a large skill and a tool with large outputs. It also adds direct pushes. Regular Claude Code sessions send their installed skills: project skills for each team and personal skills for each person. Growth adds `pr-review` with the review skill change and runs it in 70% of its sessions. `legacy-release` and `ios-build` are installed and never run. Use a new, empty database for each run.

Both scripts use one timeline for prompts, requests, tools, approvals and turn ends. Each Claude Code request reports the cost of its tokens at the configured price on the request date. Geared estimates Codex costs from tokens when it builds the totals. A pull request stays open if its simulated close time is after the last complete day.

```sh
GEARED_DEV_DB=geared_demo mix ecto.create
GEARED_DEV_DB=geared_demo mix ecto.migrate
GEARED_DEV_DB=geared_demo mix run priv/repo/demo_seeds.exs
GEARED_DEV_DB=geared_demo GEARED_GITHUB_TOKEN=unused GEARED_GITHUB_SYNC=off PORT=4001 mix phx.server
```

## Scale

`priv/repo/scale_seeds.exs` makes the data of a large company: 200 people in 15 teams, 180 days, and 3 to 8 sessions per active person on weekdays. One person runs one session each weekend day. OpenTelemetry goes through the ingest path. The hook rows come from the same functions as the hook endpoint. Use a separate database:

```sh
GEARED_DEV_DB=geared_scale mix ecto.create
GEARED_DEV_DB=geared_scale mix ecto.migrate
GEARED_DEV_DB=geared_scale mix run priv/repo/scale_seeds.exs
```

An earlier version produced the following sample on a laptop with 10 cores. Generation took 4 minutes. Sorting took 6 more minutes.

- 119,793 sessions.
- 13.3 M events: 4.5 M tool results, 4.5 M hook tool sizes, 2.2 M model requests, 1.2 M turn ends and prompts from the hook, 480,000 prompts, 180,000 commits, 120,000 configuration fingerprints, 73,000 permission decisions and 39,000 pull request links.
- 320,000 metric points and 440,000 payloads.
- 39,000 agent pull requests, 3,000 human pull requests and 10,500 direct pushes.

The database is 8.8 GB, and 10.5 GB with the indexes and the session facts. The events table is 8 GB of it.

The timings of each page and a design for faster pages are in `docs/rollups.md`. At this size, most pages take seconds, and some pages pass the 15 s query timeout at 90 and 180 days.

Geared sets `work_mem` to 64 MB for its database connections, so Postgres keeps the sorts of the pages in memory. Each connection can use this amount for each sort, so make sure that the database server has the memory for the pool size (10 connections by default).

Geared sets `work_mem` to 64 MB in the startup packet when it connects. PgBouncer refuses a startup parameter that it does not know, so set `ignore_startup_parameters = work_mem` in `pgbouncer.ini`. PgBouncer then ignores the value, so also set it on the database role: `ALTER ROLE geared SET work_mem = '64MB'`.

## Team size

Every page shows its numbers for teams of all sizes, also for a team of one person. Geared hides no number, chart, row or page because a group has few people.

The roles decide what each person sees (see "Roles"):

- A member sees only their own person page and sessions. A member also sees the org totals. In an org of two people, these totals include the work of the other person.
- A lead sees all data, every person page included.
- An admin sees all data. An install without people has no login, and every visitor has the access of an admin.

Some numbers need a minimum sample, because a ratio or a correlation from few data points changes too much to be useful. These minimums count turns, labels, sessions, deliveries, hours or team weeks, never people. Below a minimum, a value still shows with a low confidence label. Only a verdict waits: the color of a change, an effect, a quadrant or a correlation.

- Turn classes and the attention flow: 50 human turns (`config :geared, :min_turns`), for the low confidence label. The labels use the same number of labels.
- Practices: 30 sessions and 10 delivered changes on each side of a comparison (a practice, a skill or an MCP server).
- Person numbers and the answers: a low confidence label marks a ratio from fewer than 10 deliveries, or for Leverage fewer than 10 human hours (`config :geared, :low_confidence`).
- Cost and quality chart: 10 deliveries for a full dot and its quadrant. A unit with fewer is a hollow dot.
- Changes: the verdict of Leverage and Cost comes from the effect by week, which needs 3 team weeks before and after the change. The other rows have no verdict.
- Change impact: 3 team weeks in each group and 2 comparison teams, else 3 calendar weeks before and after the change.

## What Geared stores

Geared stores only the OpenTelemetry attributes that it reads. The list is in `Geared.Ingest.Attributes`, with a comment for each key that names the code that reads it. Geared removes every other attribute before it writes a payload or a row, in resource, scope, log, metric point and exemplar attributes, and inside a `kvlistValue`. Examples of removed attributes are `prompt`, `prompt_text`, `response`, `arguments`, `tool_parameters`, `host.name`, `os.type`, `terminal.type`, `user.account_uuid` and `organization.id`.

- The list keeps the person and the team: `user.email`, `user.account_id`, `user.id` and `team.name`. Geared uses `user.account_id` and `user.id` as the person when the agent sends no email.
- For an API error, Geared keeps only the status code (`status_code`, `http.response.status_code`). It removes the error message, because the message is free text. For a tool call, it keeps the error type, for example `ShellError`. For an MCP server connection, it keeps `status`, `server_name` and `error_code`, and removes the error message (`error`).
- A log body stays only when it is an event name, such as `claude_code.api_request`. Codex sends some log lines with free text as the body, and Geared removes that text.
- Geared reads the command prefix and the skill name from `arguments` and `tool_parameters` before it removes them. Only the result is stored (see "Claude Code").
- Outside the attributes, Geared keeps only the fields of the OTLP schema, for example `timeUnixNano`, `body`, `severityText` and `dataPoints`. It removes every other key at every level, for example an unknown key at the top of a JSON body. The list of fields is the protobuf schema in `Geared.Ingest.Protobuf`, so the JSON and the protobuf paths keep the same fields. A field keeps only a value of its type: a map under a text field is removed.
- The payload keeps some schema fields that Geared does not read, for example `description`, `unit`, `severityText`, `traceId` and `spanId`. These fields describe the telemetry and hold no prompt text.
- A hook body is not stored. A hook row keeps only fixed values (see the `events` table below).

Older versions of Geared stored all attributes except 7. Those rows keep the extra attributes until you remove them:

1. Run `mix geared.prune_attributes`. In a release, run `bin/geared rpc "Geared.Ingest.prune_stored()"`.
2. The task removes the attributes that are not on the list from `events`, `metric_points` and `otlp_payloads`, and the error message from `api_error` rows. It changes 10,000 rows at a time and prints the number of changed rows. A second run changes nothing.
3. The task rewrites most OpenTelemetry rows. Run it when the load is low, and run `VACUUM` on the three tables after it.


- `otlp_payloads`: every request body after the removal above. A parse error does not lose data, and new metrics can come from old payloads.
- `events`: one row for each log event or hook call, with a common `kind` for all agents.
  - From OpenTelemetry: `request`, `tool_result`, `tool_decision`, `prompt`, `api_error`, `session_start` and `skill` (a Claude Code `skill_activated` event, with the skill name).
  - From the hooks: `turn_start` (a prompt), `turn_end` (a Stop), `subagent_start`, `subagent_stop`, `session_config`, `tool_size`, `request` (OpenCode), `pull_request` (a link between a session and a pull request) and `commit` (a commit that an agent made).
  - Signal rows: `permission_mode` (a change of the Claude Code permission mode), `notification`, `permission_request`, `tool_failure`, `session_end`, `interrupt` and `agent_response` (Cursor). A signal row is not agent work. It does not change the times of turns, prompts, human time, session times or session counts. The turn rows read signal rows only for the features of the turn classes (see "Turn classes") and for the human segments: interrupts, the session end and the `idle_prompt` notification (see "Human hours").
  - `data` keeps the common keys. Claude Code rows also keep `prompt_id` (from `prompt.id`), so a request, a tool call or a decision joins to its prompt. A decision keeps `permission_mode`. A prompt keeps `command_name` and `command_source` when it runs a slash command. A Stop keeps its `prompt_id`. Rows that arrived before these keys existed have the values only in `attributes`.
  - A hook row keeps only fixed values: lengths, counts, flags, IDs and values from a short list, for example the permission mode, the turn ID, the paste ratio of a prompt and the type of a notification. Geared drops a value that is not in the list of its field. The exceptions are the skill list of a session start, which goes to `session_skills`, and the context sizes of a turn end or a session end, which go to `session_contexts`.
- `pull_requests`: one row for each linked pull request and each human pull request of the baseline (`author_kind`), with the title, state, times, line counts, commit SHAs, reviews, verification signals and issue keys from GitHub.
- `direct_deliveries`: one row for each agent commit that has no pull request 7 days after the commit. It is not a delivery. The row stops the sync from asking GitHub about the commit again.
- `deployments`, `delivery_production`, `pull_request_survival` and `config_groups`: tables of removed features. The migration `20261203000929` drops them, and the after-merge columns of `pull_requests` and `direct_deliveries`.
- `turn_labels`: the opt-in labels of the turn classes (see "Labels").
- `metric_points`: one row for each metric data point, histograms included, with a common `measure`: `lines_added`, `lines_removed`, `commits`, `pull_requests`, `edits_accepted`, `edits_rejected`, `agent_seconds` and `human_seconds`.
- `record_hash` on `events` and `metric_points`: a hash of each OpenTelemetry record as it arrived, with the attributes that Geared drops. An exporter sends a batch again after a timeout or a network error, also when Geared stored the first one. Geared skips a row whose hash it already has, so a batch that arrives twice adds its rows once. Rows from before this column have no hash.
- `session_contexts`: the context sizes of each session (`geared_context`), one row for each session. Each send has the totals of the session so far, so the latest send wins. A send with an older time does not replace a newer one.
- `session_skills`: the installed skills of each session start, one row for each session and skill list: the names, the scopes and the folder names (see "Skills"). The skill numbers read this narrow table, not the `session_config` rows of the large `events` table. The MCP server lists come from the `session_config` rows, through the index on the kind and the time of `events`.
- `session_facts`: the agent, the team, the person and the first time of each session, from its raw rows. Each insert of raw rows adds the facts of its sessions. The pages read the team and the person of a session from here, also after retention deleted its raw rows.

The OTLP and hook endpoints need an ingest token after the first token exists. Before that, they have no authentication. Do not expose Geared to the internet without tokens and people. Geared does not redirect to HTTPS. Put TLS on a proxy in front of Geared, and set `PHX_HOST` to the public host name.

## Retention

By default, Geared keeps every raw row. An admin can set a limit in days on the settings page. The minimum is 32 days, because a budget alert needs the spend of the whole calendar month.

When a limit is set, Geared deletes old raw rows once an hour:

- `events`, `metric_points`, `session_skills` and `session_contexts` with a `time` before the limit, in batches of 10,000 rows.
- `otlp_payloads` that Geared received before the limit and that have no rows left.

Geared keeps these rows at every age:

- The `pull_request` and `commit` events. They link sessions to pull requests, and the GitHub sync reads them to know which pull requests an agent made.
- `pull_requests` and `direct_deliveries`.
- `session_facts`, so an old pull request keeps the team and the person of its session.

The pages read the raw rows. A range that starts before the limit shows only the rows after the limit, with the label of the full range. What each page can still show for a period before the limit:

- **Overview, person page and digest:** the merged changes, rework and rejected pull requests, by team. Human hours, spend, attention and work types are not there, so Leverage and Cost are not correct for that period. A change from the previous period shows only when the data covers the whole previous period, so a limit of 60 days or less hides the change of the 30-day range.
- **Outcomes:** the pull requests, the merge rate and the review numbers. The cost of a pull request and the spend by issue key are not there.
- **Delivery:** the pull requests. The sessions, the cost and the hook coverage are not there.
- **Changes:** a comparison reads up to 28 days before and 28 days after a change. A change that is older than the limit minus 28 days has only the pull request numbers.
- **People:** the supervision trend and the Leverage and Cost trend of a person read the last 8 weeks.
- **Usage, context and cost, skills, permission prompts and session pages:** nothing.

On the scale data (see "Scale"), a limit of 90 days deleted 6.6 M events and 160,000 metric points in 77 s. Postgres reuses the space of deleted rows for new rows, so the database file does not get smaller after the first delete. It stops growing when the deletes keep up with ingest. Run `VACUUM FULL` to make the file smaller. It locks the tables while it runs.

## Pages

Every page opens on the last 30 days. The practices and labels pages open on the last 90 days, because their statistics need many sessions or labels. The range row at the top of each page changes the window.

Each page in the navigation has the same order: the question as the title, one answer sentence with a freshness line, at most 3 charts, the findings of its area and one table. A test checks the answer line and the freshness line of each page (`test/geared_web/page_anatomy_test.exs`).

The long tables (sessions, waste, pull requests, people, spend, toolset and permissions) show 50 rows for each page, with the total count and page links at the bottom. The page, the sort and the direction are in the URL, so a link gives the same rows. "Export CSV" downloads all rows of the same query, with the same access rules and filters, from `/export/<table>`. The CSV has raw numbers, with the unit in the header, for example "Cost (USD)". "Copy as text" copies the rows of the page as a Markdown table.

The navigation has Home and Delivery at the top, then four groups.

- **Home (`/`):** what did the agents deliver, at what cost and human time? One answer sentence and the three totals: Delivered, Spend and Human time, each with its change. Under the totals: changes per human hour and cost per change, each with its base. Then the signals, the top 3 findings, the totals week by week, the numbers by team when teams exist, and the metrics table with "Copy as text".
- **Delivery (`/delivery`):** which agent changes merged? The delivered changes and the spend that never reached main. The path from session to merge, what happened to the agent pull requests, agent and human pull requests, verification signals and review load. One pull request table with an agent and a repository switch.

People:

- **Adoption (`/adoption`):** who uses the agents, and how? The active people per week, the adoption stages and one row for each person, with the stage and small bars for human time and delivered changes. Only a lead or an admin opens the page. A member goes to their own person page.
- **Attention (`/attention`):** where do people spend their time with the agents? The flow of the human hours (see "Attention flow"), the prompts and waits, and the agent work of each person.
- **Sessions (`/sessions`):** which sessions ran, and what did they cost? All sessions of the range, with filters for team, person, agent, mode and outcome. Each row links to the session, the person and the team. A member sees only their own sessions. Every drill link of the other pages opens this list with the same filters.

Cost:

- **Spend (`/spend`):** what do we spend, and do we stay in budget? The spend with its change and the forecast of the month. The spend by day or week, the budget of this month, the findings, and one table with a switch: by person (with the Unassigned row), by model (a model without a list price shows "not priced"), by repository, by agent, by issue key, by plan, and by team when teams exist. The CSV export follows the switch. By plan splits the spend by the subscription plan that Claude Code sends as `anthropic.plan`, for example `max`. A subscription has a fixed price, so its row is what the same requests cost on the API, not the bill. Use above the limits of a plan is extra usage at API rates, and no telemetry marks it. "No plan sent" has the other agents, the Claude Code sessions without a plan, and all sessions before 2 December 2026, when Geared started to store the attribute. A second switch shows the same table by month: the last 12 months as columns, with a total row. A link opens the sessions sorted by cost.
- **Context (`/context`):** what fills the context, and what does it cost? Context read again, context written, new input and output, split from the reported cost by list prices. The spend waterfall (see "Cost charts"), the cost per request by session age, what fills the context, and the savings estimates (see "Savings estimates").

Improve:

- **Practices (`/practices`):** which ways of working go with more delivered changes or a lower cost? Sessions with and without a practice, a skill or an MCP server, with one gate (30 sessions and 10 delivered changes on each side) and one 95% interval. Only admins and leads open the page.
- **Toolset (`/toolset`):** which skills, MCP servers and tools help, fail or cost too much? A kind switch for tools, MCP servers, skills, plugins and subagents. Each kind has one table, and all kinds except plugins have charts of the most failures or the most use and the highest cost (see "Skills", "MCP servers", "Plugins" and "Subagents").
- **Permissions (`/permissions`):** which tool calls wait for an approval by hand? The tools that people approve by hand, and allow rules that would remove those prompts. Each decision counts once: approved by hand, rejected by hand, rejected by a rule or allowed by a rule. A rule is the configuration or a hook. Stopping a tool call at the prompt (`user_abort`) is a reject by hand. Geared never suggests a rule for all Bash commands.
- **Changes (`/changes`):** did our change help? The changes that people marked, the numbers before and after the selected change, and its impact by week (see "Changes: before and after").

Workspace:

- **Setup (`/setup`):** the first token, the tokens of the person, the command for each agent, the first event, the configuration that keeps telemetry on, the hooks and the data that Geared received from each agent.
- **Data health (`/data-health`):** can we trust the numbers? The people who send OpenTelemetry and the hook, the hook coverage, and the signals of each person. Every empty card links here.
- **Settings (`/settings`):** the monthly budget and the Slack webhook of each team, the spend of the current month, a button that sends a test digest, and the paid seats of each agent. Only an admin can open it.
- **Admin (`/admin`):** people, roles, teams and ingest tokens. Only an admin can open it.

Drill pages have no entry of their own. The navigation shows them under their parent:

- **Person (`/people/:email`):** under Adoption. The answer, the adoption stage, the three totals of the person with their change, and changes per human hour and cost per change next to the median of everyone (of the team when teams exist). Then the practices, the findings, the weekly line and the rows. A member opens only their own person page. The header names who can open the page.
- **Session (`/sessions/:id`):** under Sessions. The anatomy of the session (see "Session anatomy"), then its prompts, model requests, tool calls, decisions and errors, with a running cost.
- **Tool failures (`/tool-failures`):** under Toolset. The failed calls of one tool or MCP server, by error kind.
- **Waste (`/waste`):** under Context. The sessions behind one waste step of the spend waterfall, with the waste of each session.
- **Labels (`/labels`):** under Attention. The opt-in labels of your own turns, and the agreement of the labels with the rules by class (see "Labels").
- **First admin (`/first-admin/<code>`):** adds the first admin with the setup code from the log. It gives 404 after the first person exists.

Old links still work: `/review` opens Home, `/usage` opens Spend, `/people` opens Adoption, `/outcomes` opens Delivery, `/drivers` and `/configs` open Practices, `/mcp` and `/skills` open Toolset, and `/health` opens Data health.

## Metric labels

- Cost on a subscription plan is the API-equivalent price, not money spent.
- The dashboard shows a change from the previous period only when the data covers the whole previous period.
- Lines of code are volume, not value.
- Edit accept rate is a signal of tool quality, not of productivity.
- Claude Code reports human and agent time. Codex reports agent turn time only.

## Tests

The tests use no stubs, fakes or mocks. The decisions are in functions that the tests call with real data: rows in Postgres, real files, responses that were recorded from the public GitHub API (in `test/support/fixtures/github`) and real Slack response shapes. Only a thin network layer talks to GitHub, Slack or the Geared server, and the external tests below cover it.

- **Server:** run `mix test`. No test sends a message to Slack or a request to GitHub.
- **Client:** run `cargo test` in a clone of geared-team/geared-cli. The tests use a temporary queue folder and a closed port for a server that is down.

The external tests send real requests. They do not run by default.

- **GitHub:** run `mix test --only external`. The tests call the public GitHub API without a token. GitHub allows 60 anonymous requests an hour, and one run makes 12.
- **Slack:** make an incoming webhook for a test channel. Then run `GEARED_SLACK_TEST_WEBHOOK=<webhook URL> mix test --include external`. The channel gets two digests. Without the variable, the test is skipped.
- **Client and server:** start a Geared server. Then run `GEARED_TEST_SERVER=http://localhost:4000 cargo test -- --ignored` in a clone of geared-team/geared-cli. If the server has ingest tokens, also set `GEARED_TEST_TOKEN`. The test sends one turn end in the session `geared-client-test`.

## Prototype scripts

The `prototype/` folder has Python scripts that read local Claude Code transcripts in `~/.claude/projects`. They compute session time, human attention, skill context use and the outcomes of pull requests that agents opened. Run them with `uv run prototype/<script>.py`.
