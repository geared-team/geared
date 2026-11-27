# Geared

Geared is self-hosted analytics for people and teams that use coding agents. It receives the OpenTelemetry data that Claude Code and Codex export. It shows sessions, tokens, cost, output, edit decisions, active time, tool errors and permission prompts.

Geared measures leverage by team, and also for each person. A lead sees Leverage, Cost and Slip for each person in their teams, and an admin sees them for everyone. A member sees only their own numbers. The people page compares the people of the selected teams, and each person has a page with their own numbers for each week, their agent profile, their supervision load, their sessions and their pull requests (see "Per-person numbers"). People are identified by the email that the agent sends. The stored rows keep only the attributes that Geared reads, including `user.email` and the account ID that identifies a person without an email (see "What Geared stores"). After the first person exists, everyone must log in, and each person sees only the data of their role and teams (see "People, roles and login").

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
   OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4000 \
   claude
   ```

4. Open http://localhost:4000. The overview shows your session about 5 s after the first prompt.

With Podman, write `podman compose` in place of `docker compose`. `podman compose` needs a Compose provider: `docker-compose` or `podman-compose`. The path worked with both, with Compose v2.23 and with podman-compose 1.2.0.

- Nobody logs in, because Geared runs open until the first person exists. Every visitor has the access of an admin, so the overview shows the numbers of your team of one person (see "Minimum group"). The port listens only on 127.0.0.1, so other machines cannot open Geared. To add a login, see "Add the first admin".
- OpenTelemetry alone shows the session, its cost, tokens, prompts, tool calls and human attention. The Geared client adds commits and pull request links, so Leverage, Cost per change and Slip get numbers (see "What the Geared client adds").
- To see full pages before your own data arrives, click "Load sample data" on the setup page (see "Sample data").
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

Compose pulls the image in `GEARED_IMAGE`. The default is `ghcr.io/geared-team/geared:latest`. The "Image" workflow builds it for linux/amd64 and linux/arm64 at each version tag (`v1.2.3`), and pushes the tags `1.2.3`, `1.2` and `latest`. A manual run of the workflow pushes `edge` and the commit SHA. To use your own build, run `docker build -t ghcr.io/geared-team/geared .` in this folder before `docker compose up -d`. The build took 94 s on 4 CPUs.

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
- `GEARED_GITHUB_TOKEN`: GitHub access for pull request outcomes.
- `GEARED_TIMEZONE`, `GEARED_PRODUCTION_ENVIRONMENTS`, `GEARED_MIN_GROUP_SIZE` and the SMTP variables: see the sections below.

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

- **admin:** sees all data. Invites people, sets their roles and teams, and makes ingest tokens on `/admin`.
- **lead:** sees the data of their teams: Leverage, Cost and Slip for each person in their teams, the people page, the person pages and the sessions. A person page of a lead shows only the data of the teams of the lead.
- **member:** sees the aggregate pages of their teams under the minimum group, and only their own person page and sessions. A member who opens the people page goes to their own person page.

A person can be in more than one team. A lead leads all of their teams, because the role is the same for all teams of a person.

A team on the admin page has the same name as `team.name` in the data. One function, `Geared.Accounts.analytics_filters/3`, decides what each person can read. A lead who puts another team in the URL goes back to the home page.

Geared compares the email of a member with `user.email` in the data. The two must be the same, letter case included.

### Login emails

- **Dev:** Geared keeps the emails in memory. Open http://localhost:4000/dev/mailbox to see them. The login page shows a link to the mailbox.
- **Tests:** the Swoosh test adapter keeps the emails in the test process. No email leaves the machine.
- **Production:** set the variables below. Geared sends the emails over SMTP with STARTTLS.
  - `SMTP_HOST`: the SMTP server, for example `smtp.example.com`.
  - `SMTP_PORT`: the port. The default is 587.
  - `SMTP_USERNAME` and `SMTP_PASSWORD`: the login for the SMTP server.
  - `GEARED_MAIL_FROM`: the sender address. The default is `geared@localhost`.

Without `SMTP_HOST`, production writes each email to the log, with the link. A person who can read the log can log in as the receiver of the email, so set `SMTP_HOST` on a shared server.

## Connect an agent

Open http://localhost:4000/setup. The page has three steps:

1. Make an ingest token. Enter a team name and click "Make a token". Geared adds the team and shows the token once. The commands on the page contain it. A single developer on one machine can skip this step.
2. Copy the command for Claude Code or Codex into a terminal. The command sets the variables only for that process, so it changes no file.
3. Give the agent a prompt. The page shows "waiting" until the first event arrives, then links to the overview. With fewer than 5 people, the overview shows a notice instead of numbers. A person alone who logs in with the email that the agent sends sees the numbers (see "Minimum group").

The commands use the address that your browser used to open Geared. Open Geared with the address that the machines of the agents can reach. When the browser opened `localhost`, the commands use `127.0.0.1`: an agent can try the IPv6 address `::1` first, and Compose publishes the port only on `127.0.0.1`.

Below the three steps, the page shows the configuration that keeps telemetry on for every session, the managed settings for a company, the hooks that link pull requests, and the other agents. It also shows when Geared received the last event from each agent.

Geared accepts OTLP over HTTP with protobuf or JSON, on `POST /v1/metrics` and `POST /v1/logs`. It also accepts bodies compressed with gzip. Agent hooks send JSON to `POST /v1/hooks`.

### What the Geared client adds

OpenTelemetry alone is enough to see a Claude Code session on the overview. A test from empty volumes with a captured Claude Code session (OpenTelemetry only, 3 prompts over 11 minutes) showed:

- On the overview: 1 interactive session, its spend, 3 prompts, the share of short prompts, the time that the agent waited for a person (median 6 min), 0.2 human hours and the work type of the session.
- On the session page: the duration, the cost, the requests, the tokens and a timeline of prompts and model requests.
- Leverage, Cost per change and Slip had no numbers, because Geared knew no commit and no pull request of the session.

Human hours come from the OpenTelemetry prompts when a session has no hook prompts (see "Human hours").

The hooks and the Geared client add these facts:

- The SHA of each `git commit` and the URL of each `gh pr create`. With `GEARED_GITHUB_TOKEN`, Geared then finds the merged pull requests and the direct pushes, and Leverage, Cost per change and Slip get numbers.
- The end of each turn (Stop), so the turns, the waits and the human hours are exact.
- The features of each prompt for the turn classes, the subagents, the permission prompts, the interrupts, the configuration fingerprints and the names of the installed skills.

The client is a Rust program in the `client` folder. There is no download yet. To get it, build it from the source with `cargo install --path client`, then add the `hooks` block from the setup page (see "The Geared client").

### Ingest tokens

Agents send an ingest token in `Authorization: Bearer <token>` to `/v1/logs`, `/v1/metrics` and `/v1/hooks`.

An admin makes the first token on `/setup` (see "Connect an agent"). To make more tokens:

1. Open `/admin` as an admin.
2. Add a team.
3. Make a token for the team. Copy the token: Geared shows it only once and keeps only a SHA-256 hash.
4. Open `/setup` and paste the token. The setup page puts it into each configuration.

The token decides the team of the data. Geared replaces the `team.name` that the agent sends, and the `x-geared-team` header of the hook, with the team of the token.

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
OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4000 \
OTEL_EXPORTER_OTLP_HEADERS="Authorization=Bearer <token>" \
claude
```

To send data from every session, add the same variables to the `env` block in `~/.claude/settings.json`. To link pull requests to sessions, install the Geared client and add the `hooks` block from the setup page (see "The Geared client"). For every machine in a company, put both blocks in `managed-settings.json`.

Claude Code exports metrics every 60 seconds and events every 5 seconds. Set `OTEL_METRIC_EXPORT_INTERVAL=10000` to get metrics every 10 seconds.

Set `OTEL_LOG_TOOL_DETAILS=1` to let the permission report show Bash commands and suggest rules such as `Bash(git status *)`. Geared keeps only the command and its subcommand, for example `git status`, and removes the full command. The same variable gives the names of the skills of a person, a project or a plugin. Without it, Claude Code sends `custom_skill` instead of the name, and the skills page counts these runs without a name.

### Codex

To test with one run:

```sh
codex \
  -c 'otel.exporter={ otlp-http = { endpoint = "http://localhost:4000/v1/logs", protocol = "binary", headers = { "Authorization" = "Bearer <token>" } } }' \
  -c 'otel.metrics_exporter={ otlp-http = { endpoint = "http://localhost:4000/v1/metrics", protocol = "binary", headers = { "Authorization" = "Bearer <token>" } } }'
```

To send data from every run, add an `[otel]` block to `~/.codex/config.toml`. Also add the hook from the setup page to `~/.codex/hooks.json`. Codex runs a new hook only after you trust it in `/hooks`.

Codex sends tokens but no cost. Geared estimates the cost from the tokens and the list prices in `config :geared, :model_prices`, and marks it as estimated. The estimate leaves out long context prices, cache write prices and fast mode, so it can be low. A model without a price has no cost.

### Gemini CLI, Cursor and OpenCode

The setup page shows the configuration for each one.

- **Gemini CLI:** OpenTelemetry over HTTP (`telemetry.otlpProtocol: "http"` in `~/.gemini/settings.json`) and hooks on `AfterTool`, `BeforeAgent`, `AfterAgent`, `Notification`, `SessionStart` and `SessionEnd`. Geared maps the documented event names, but it has no capture of real Gemini CLI data yet. Gemini CLI sends no cost, and Geared has no Gemini prices.
- **Cursor:** hooks in `~/.cursor/hooks.json` on `afterShellExecution`, `postToolUse`, `postToolUseFailure`, `beforeSubmitPrompt`, `afterAgentResponse`, `stop`, `sessionStart` and `sessionEnd`. They give commits, pull requests, turns, interrupts, session ends and the person. Cursor sends OpenTelemetry only on the Enterprise plan, and its Admin API gives daily totals for each person without sessions, so Geared does not use them yet. Cursor sessions show without tokens or cost.
- **OpenCode:** a plugin, `client/opencode/geared.ts`, that sends the prompts of a person, shell commands, turn ends and the tokens and cost of each step to the Geared client. The prompt goes through the client as a `UserPromptSubmit` event, so only its length and fixed features leave the machine, and OpenCode sessions get turns and human hours. OpenCode 1.x sends the prompt from the `chat.message` hook, and 2.x from the session `prompt` hook. The current OpenCode documentation does not list the 1.x hook, so it is not verified. The 2.x documentation lists no turn end, so a 2.x turn ends at the last event before the next prompt when the event stream has no `session.idle`. OpenCode has no OpenTelemetry metrics. The plugin follows the OpenCode documentation and is not tested with a real OpenCode yet.

### Variables that Geared uses

- An ingest token sets the team. On a server without tokens, `team.name` in `OTEL_RESOURCE_ATTRIBUTES` sets the team.
- Geared sums delta metrics only. Delta is the default of both agents. Do not set `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE=cumulative`.
- Geared does not need prompt text. Keep `OTEL_LOG_USER_PROMPTS` unset.

## Pull request outcomes

The outcomes page shows what happened to the pull requests that agents opened: merged, closed or open, the time to merge, the cost and the code survival.

Geared links a session to a pull request in these ways:

- An agent hook. After each shell command, a PostToolUse hook in Claude Code or Codex calls the Geared client (`geared hook`). The client sends the event to `POST /v1/hooks` with the repository, `HEAD` and the team in headers. The client sends only the pull request URL of `gh pr create` and the commit SHA of `git commit`. The command and its output stay on the machine. Geared keeps the URL, and the commit SHA with the repository. It drops the rest of the JSON. The setup page shows the hook next to the OpenTelemetry settings.
- The sync asks GitHub which pull requests contain each agent commit. This finds pull requests that a person opened from agent commits, also after a squash merge.

Geared writes nothing into commits or repositories. A commit that a person rewrites before the push, for example with a rebase, loses its link.

Claude Code does not pass `OTEL_*` variables to hooks, so the hook command has the token as `--token`. On a server without tokens, it has the team as `--team`. Without both, the team of a hook row comes from the OpenTelemetry rows of the same session.

### Human baseline

The outcomes page shows agent pull requests next to human pull requests in the same repositories and the same range. A human pull request is a pull request that no agent session is linked to. Geared does not keep pull requests that bots open, for example Dependabot. A pull request from a machine without the agent hook counts as human.

The sync reads the pull request list of each repository that has agent pull requests. Each sync reads at most 3 list pages (300 pull requests) for each repository, and at most 30 human pull requests that were opened in the last 30 days. When a sync links a pull request to an agent session later, the pull request becomes an agent pull request.

For each pull request, the sync reads the pull request, its commits, reviews and files, and the check runs of its last 5 commits. That is about 10 requests for each pull request, so a sync makes at most about 330 baseline requests for each repository. Human pull requests that were open at the last read are read again, under the same cap of 30. A merged pull request is not read again after Geared has its signals.

Code survival adds requests for merged pull requests of both groups: 1 file list and 1 blame request for each changed file, at each age (0, 7, 30 and 90 days). Geared does not measure survival for a pull request that changes more than 100 files, so one measure costs at most 101 requests. The checks on the merge commit add 1 request for each merged pull request, and the revert search reads at most 10 pages of commits for each repository. A GitHub token allows 5,000 requests an hour.

The baseline has the same numbers for both groups: merge rate, time to merge, commits after open, reviews, time to first review, changes requested, reverts, merge check failures and code survival at each measured age. The Slip answer adds the revert shares of both groups when both are known. The numbers show what happened, not why.

### Verification signals

- Test files: the share of pull requests that change a path with `test/`, `tests/`, `spec/`, `__tests__`, `_test.`, `.test.` or `_spec.`.
- CI failures: the share of pull requests with check runs where a run failed or timed out before the merge, on one of the last 5 commits. A cancelled run does not count, because a new push cancels the runs of the earlier commit.
- Rubber stamps: the share of approved pull requests with an approval and no review comments (no inline comments and no review text), or an approval at most 5 minutes after the last commit before it.

### Issue keys

Geared reads issue keys from the title, the body and the head branch of each pull request: Linear and Jira keys such as `ENG-123`, and GitHub references such as `#123`, `fixes #123` and `owner/repo#123`. A key in a branch can use small letters (`eng-123-fix`). A bare `#123` gets the repository of the pull request. The "Spend by issue" card shows the pull requests, the merged pull requests and the spend for each key. The cost of a session is split evenly across the keys of its pull requests.

### The Geared client

The `client` folder has the Geared client, a small Rust program. It works like the local agents of other tools: the hook writes, and a background process sends.

1. `geared hook` reads the hook event on stdin. It keeps tool calls (the SHA of `git commit` and the URLs of `gh pr create`, the others as sizes), prompts (as lengths and features), and the IDs and fixed values of other events. It writes each one to a file in `~/.geared/queue`. It always exits 0.
   - For `git commit`, it sends only the short SHA from the output, as `commit_sha`. For `gh pr create`, it sends only the pull request URLs from the output, as `pr_urls`. The client finds these commands and values with the same rules as the server. The command, the commit message and the rest of the output never leave the machine.
   - For a tool call that is not a commit or a pull request, it sends only the tool name and the sizes in bytes of the input and output. The content never leaves the machine.
   - For a prompt, it sends only the length, the origin and the features in the table below. Only the client sees the text.
   - For any other event, it sends only the fields in the table below. The last assistant message, the notification text, the tool input of a permission request, the transcript paths and the working folder never leave the machine. An unknown field is never sent.
   - At `SessionStart`, it adds hashes (FNV-1a) of `CLAUDE.md` and `AGENTS.md` in the project and in the user folders. Only the hashes leave the machine. Geared groups sessions by these hashes on the configurations page.
   - At `SessionStart`, it also adds the names of the installed skills (see "Skills").
2. Then it starts `geared sync` in its own process group, so the agent does not wait for it.
3. `geared sync` sends the queue in order. It removes a file only after Geared accepted the event. After a network error or a 5xx, it waits 1 s, then twice as long each time, up to 60 s. After 5 minutes it stops, and the next hook call starts a new sync.
4. An event that Geared rejects (4xx) moves to `~/.geared/failed`, so it cannot block the queue.
5. Only one sync runs at a time. Geared ignores an event that it already has, so a second send is safe.

The client puts the time of each event in the `x-geared-time` header, in Unix milliseconds, when it queues the event. So a hook time and an OpenTelemetry time keep their order also in the same second. Geared also accepts the Unix seconds of older clients: it reads a value under 10^11 as seconds. A time more than 30 days old or more than 5 minutes in the future is not trusted, and Geared uses the time of arrival.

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
| `SessionEnd`, `sessionEnd`, Codex `Interrupt` | | Only the fields of every event. The client does not send the reason, the status, the duration or the error message. |
| OpenCode `Usage` | `message_id`, `tokens`, `cost` | Numbers from the plugin |

The setup page installs these hooks:

- **Claude Code:** `PostToolUse`, `PostToolUseFailure`, `UserPromptSubmit`, `Stop`, `SessionStart`, `SessionEnd`, `SubagentStart`, `SubagentStop`, `PermissionRequest`, `Notification`.
- **Codex:** `PostToolUse`, `UserPromptSubmit`, `Stop`, `SessionStart`, `SessionEnd`, `SubagentStart`, `SubagentStop`, `PermissionRequest`, `Interrupt`.
- **Gemini CLI and Cursor:** see "Gemini CLI, Cursor and OpenCode".

Each hook has a timeout of 3 s, the maximum for the Codex `Interrupt` hook.

Build it with `cargo install --path client`. Run `geared status` to see the queued and failed events and the last error.

To read the pull requests from GitHub:

1. Set `GEARED_GITHUB_TOKEN` to a token that can read pull requests and contents.
2. Click "Sync with GitHub" on the outcomes page, or run `mix geared.outcomes`.
3. In a release, run `bin/geared rpc "Geared.Outcomes.sync()"` while the server runs.

Rules of the metrics:

- Merge rate is merged pull requests divided by merged and closed pull requests. Open pull requests are not in the rate.
- The cost of a session is split evenly across the pull requests that it is linked to. Cost per merged pull request is an estimate.
- A merged pull request is not read again. A closed pull request is read again, because it can be reopened.
- Escape rate is the share of merged pull requests that were reverted on the default branch, or whose merge commit failed its checks. A revert commit says "This reverts commit <sha>", and in a squash merge that SHA is the merge commit. Geared checks merged pull requests of the last 90 days on each sync. This is the merge rule. A repository with production deployments uses the production rule (see "Deliveries and production").
- Review load: reviews per pull request, the time to the first review, pull requests with changes requested, and the share that the busiest reviewer reviewed.
- Code survival is the share of added lines of merged pull requests that git blame still gives to the pull request in the default branch. The commits of the pull request and its merge commit count, so squash merges work. Rebase merges with more than one commit, moved lines and reformatted lines count as removed. Geared measures it on the merge day and again 7, 30 and 90 days after the merge, and the outcomes page shows the curve.

## Deliveries and production

A delivery is an agent change that reached the default branch of its repository. Pull requests and reviews are only one way to check a change, so Geared counts two kinds of delivery:

- A merged agent pull request. Its commit is the merge commit, which is the squash commit for a squash merge.
- An agent commit from the hook that is on the default branch and that GitHub links to no pull request. This is a direct push. Each commit is one delivery.

Leverage and Cost on the overview count both kinds.

### Production

Geared reads GitHub deployments for each repository with an agent delivery in the last 90 days.

- A deployment counts as production when its environment is in `GEARED_PRODUCTION_ENVIRONMENTS`, for example `production,github-pages`. The default is `production`. Letter case does not matter. Geared does not use the `production_environment` flag of GitHub, because Vercel and other tools do not set it.
- A deployment succeeded when one of its statuses is `success`. GitHub marks an older deployment `inactive` when a newer one succeeds, so the latest status is not enough.
- A deployment contains a delivery when the commit of the delivery is the deployment commit or one of its ancestors on the default branch.
- A delivery reached production at the first successful deployment that contains it. The delivery page shows the median time from the first agent commit to production.

### Escape rate

Each repository uses one of two rules:

- **Production rule**, for a repository with a successful production deployment. A delivery escaped when a later successful deployment no longer contains it (a rollback to an older commit), when a failed deployment contains it and the deployment before did not, or when a revert reached the default branch after the delivery reached production. Before the first successful deployment that Geared read, a failed deployment marks nothing.
- **Merge rule**, for the other repositories. A delivery escaped when a revert of it is on the default branch, or when the checks on its merge commit or pushed commit failed.

The Slip answer and the delivery page say which rule applies.

### GitHub requests

On each sync, for each repository with an agent delivery:

1. One list of the default branch commits since the oldest delivery, at most 1000 commits (10 requests). This list shows which agent commits are on the default branch, the parents of each commit and the revert commits. The compare API needs one request for each commit or pair. GraphQL needs a token, so the tests cannot read the public API with it.
2. One request for the pull requests of each new agent commit on the default branch.
3. One request for the check runs of each direct push, until the checks finish.
4. The deployments of each production environment, at most 300 (3 requests).
5. One request for the statuses of each deployment, until it has a final state.

The sync button on the outcomes page and `mix geared.outcomes` read the deliveries and deployments after the pull requests.

## Weekly digest, budgets and alerts

Open http://localhost:4000/settings to set a monthly budget in USD and a Slack incoming webhook for each team, and for all teams.

- **Weekly digest:** each Monday at 09:00 in the dashboard time zone (`GEARED_TIMEZONE`), Geared sends a digest to each webhook. The digest of a team goes to the webhook of that team. The webhook for all teams gets the digest of all teams. The digest has the Leverage, Cost and Slip sentences of the home page for the last 7 days. Each sentence shows the change from the 7 days before. The digest also has the top 3 trim findings and a link to the overview. A digest that would point at a team with fewer than 5 people has no numbers (see "Minimum group").
- **Budget alerts:** Geared sends an alert when the spend of a team in the current calendar month passes 80% and 100% of its budget. The month is in the dashboard time zone. Spend is the cost of all model requests, the same as on the home page. An alert goes to the webhook of its team, else to the webhook for all teams. A team without a webhook and without a webhook for all teams gets no alert. The webhook for all teams follows the minimum group of the month (see "Minimum group").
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

The skills page (`/skills`) shows which Claude Code skills people have installed, which skills they run, and how sessions with a skill compare with other sessions.

### Installed skills

At each `SessionStart`, the Geared client sends the names of the installed skills to your Geared server. It reads two places, as Claude Code does:

- **project:** each folder with a `SKILL.md` in `.claude/skills` of the session folder and of each parent folder up to the root of the git repository.
- **personal:** each folder with a `SKILL.md` in `~/.claude/skills`.

The name of a skill is the `name` in the front matter of its `SKILL.md`, else the folder name. This is the rule of the Claude Code skills documentation. Claude Code reports a slash command with the folder name and a Skill tool call with the front matter name. So the client also sends the folder name when it is different, and Geared counts both names as one skill.

The rules:

- The client sends the name, the scope and the folder name. It never sends the content of a skill or the path of its folder.
- The client also sends `description_bytes`: the length in bytes of the `description` in the front matter, at most 100,000. It does not send the description text. When the front matter has no description, the client does not send the field.
- The client also sends `body_bytes`: the length in bytes of the text of `SKILL.md` after the front matter, at most 1,000,000. When the file has no front matter, the client counts the full file. The client does not send the text. When the text is empty, the client does not send the field.
- The client and the server keep at most 100 skills for each session start, sorted by name. They remove control characters and keep at most 64 characters of each name. 64 characters is the limit of a skill name in the Agent Skills format.
- The client always sends the list, also when it is empty. So Geared can tell a person without skills from an older client.
- Older clients sent one hash of the skill names. Geared still accepts that form, and it does not count those sessions as installed skills. For the configurations page, Geared makes the same hash from the list. When a skill folder has another name in its front matter, or a skills folder has files that are not skills, the fingerprint changes once after the update of the client.
- Plugin skills and the skills of Claude Code itself are not in the list. The page shows them as "Not in a list" when people run them.

### Skill runs

Claude Code reports a run of a skill in three ways. Geared reads all three and counts a session once for each skill:

- The `skill_activated` event, with `skill.name`. Claude Code sends it for the Skill tool and for a slash command.
- A `tool_result` of the Skill tool, with `skill_name` in `tool_parameters`. The key comes from the Claude Code monitoring documentation and from a real capture of Claude Code 2.1.332 in `test/support/fixtures/claude_skill_logs.json`.
- A prompt with `command_source` `custom` and a `command_name`, for a slash command. A command of `.claude/commands` has the same source, so a command counts only when a skill list has its name.

Without `OTEL_LOG_TOOL_DETAILS=1`, Claude Code sends a placeholder (`custom_skill`) instead of the name of a skill of a person, a project or a plugin. The page counts these runs as runs without a name. A slash command with the placeholder `custom` does not count, because it can be a command that is not a skill.

### The page

- **Adoption by team:** for each skill and team, the share of the active people of the team who ran the skill in the period, with a line of the weekly share over the last 8 weeks.
- **Installed and used:** for each skill, the people who have it installed and the people who ran it. A skill that people installed and nobody ran shows "Not used". Only people whose client sent a list count as installed. The page says how many of the active people did.
- **Lifecycle:** for each skill, the first time Geared saw it, the week with the most people who ran it, and the last run, from the last 13 weeks.
- **Sessions with the skill against other sessions:** the interactive Claude Code sessions of the period that ran the skill, against the sessions of the same teams that did not. Each team of the other sessions has the weight of its share of the skill sessions. The page shows the difference in Leverage (deliveries per human hour) and Cost (spend per delivery) in percent, and in Slip (escape rate) in percentage points, with a 90% band. A delivery is a merged pull request with the session as its first link, or a direct push of the session, in the period. A metric needs 30 sessions and 10 deliveries on each side, else the page shows "Too few sessions". The sessions with a skill can have other tasks, so a difference is not a cause.
- **Skills of each person:** the installed skills, the runs and the installed skills without a run. Leads and admins see each person of their teams. A member sees only their own row.

The minimum group applies to the team columns, to each skill row and to each week of the trend (see "Minimum group").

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

A lead sees Leverage, Cost and Slip for each person in their teams, and an admin sees them for everyone. A member sees only their own numbers, and the team numbers under the minimum group.

### Definitions

The numbers of a person have the same definitions as the numbers of a team (see "Deliveries and production"). One function, `Geared.Analytics.Overview.by_person/1`, computes them with the same queries as the team numbers. The person page reads the same rows, so the people table and the person page never disagree.

- **Leverage:** the deliveries of the interactive sessions of the person, divided by their human hours.
- **Cost:** the spend of the person, divided by their deliveries.
- **Slip:** the share of the deliveries of the person that escaped.
- The person of a delivery is the person of its session: the `user.email` of OpenTelemetry, else the account ID, else the email of the hook rows (Cursor).
- The human hours of a person are the union of the human intervals of all their sessions, as for a team (see "Supervision load").

The people of a team add up to the team for deliveries, human hours and spend. A person who works for two teams counts in each team, and once in the total. A ratio does not add up: the Leverage of a team is not the mean of the Leverage of its people. For example, 2 changes in 2 h and 1 change in 30 min give a mean of 1.5 per hour, but the team has 3 changes in 2.5 h, 1.2 per hour.

### Small samples

A count of n deliveries has a relative error of about 1/√n: about 70% for 2 deliveries, 32% for 10 deliveries and 16% for 40 deliveries. So the people pages mark a ratio from a small sample with an asterisk in the table, a ring on the map and a hollow point on the weekly charts:

- **Leverage:** fewer than 10 deliveries of interactive sessions, or fewer than 10 human hours.
- **Cost and Slip:** fewer than 10 deliveries.

The change from the previous period shows only when the data covers the whole previous period, and not for a ratio from a small sample in either period.

### The people page

- **Table:** the people of the selected teams with Leverage, Cost, Slip, deliveries, human hours, spend and sessions. Each column sorts. A row "No person in the data" has the sessions without a person, so the rows add up to the team.
- **Map:** each person at their human hours (across) and deliveries of interactive sessions (up), with the ratio rays of the leverage map. The color is the escape rate: 0%, under 10%, 10% to 25%, and 25% or more. Gray is a person without a delivery.
- **Team view** (`/people?view=team`): the agent fleet of the selected teams. A chart shows the sessions or the spend of each agent and model over time, by day up to 30 days and by week for 90 days. The four models with the most spend have their own color, and the other models are gray. Three counts show the MCP servers, the slash commands and the subagent types in use. The fleet reads tables without day rows, so it is on its own view and does not make the people view slower.

### The person page

- **Trend:** Leverage, Cost and Slip for each of the last 8 weeks of 7 days, one chart for each metric.
- **Agent profile:** the agents and models, with their share of the sessions and of the spend. The MCP servers, the slash commands and the subagent types. The permission mode of the human turns, and the share of approvals that a rule gave. The configuration groups, as on `/configs`.

Limits:

- A session that uses two models counts for each model, so the shares of sessions can add up to more than 100%.
- An MCP server comes from the tool name `mcp__<server>__<tool>` that Claude Code sends. A tool of another agent without this name is not an MCP tool.
- Claude Code sends the name of a built-in slash command. It sends `custom` or `mcp` for the commands of a project or an MCP server, so all of these count as one command each.
- The permission mode comes from the hook prompt. A session without the hook has no mode.

## Habit, seats and supervision load

### Active days and habit

An active day is a local date with at least one human prompt in an interactive session or one permission prompt that the person answered by hand. A human prompt follows the rules of human time: a hook prompt with the origin `human`, or the OpenTelemetry prompts of a session without hook prompt IDs. Agent work alone does not count, for example a model request, a Stop while a background task runs, a task notification or an autonomous session. The "Active days" column of the people page uses this rule.

The people page shows the habit of each team in the 28 local days that end today. 28 days have 20 weekdays. Each person gets a band from their active days in these 28 days:

- Tried: 1 day.
- Occasional: 2 to 7 days.
- Regular: 8 to 15 days.
- Daily: 16 days or more, 80% of the weekdays.

For each team, the page shows how many people are in each band, and the coverage: the people on the team roster in the regular or daily band, divided by the people on the roster. The roster is the members of the team on the admin page. A team without members shows "No roster". The band of a person counts all their active days that the page shows: with a team filter, or for a lead, only the days in those teams. A person counts for each team that they worked for.

A team cell needs at least 5 people (see "Minimum group"). The bands count the people with an active day for the team. The coverage counts the roster. A cell with fewer people shows "Fewer than 5 people", unless the viewer may see every person of the cell (see "Minimum group").

### Seats

An admin enters the number of paid seats of each agent (Claude Code, Codex, Cursor, Gemini CLI and OpenCode) on `/settings`. The seats are for the whole organization. The people page shows for each agent with seats:

- The paid seats.
- Active: the people who used the agent in the last 30 days. This number follows the team filter.
- Idle: the people who last used the agent 30 to 90 days ago, by name.

Both use the last session of each person, so no person is active and idle at the same time.

Geared does not know who holds a seat. A person who used an agent counts as a holder. OpenCode sends no person, so OpenCode shows no active people.

### Supervision load

The supervision load shows how much agent work each person watches over. These are signals to talk about with the person. Only interactive sessions count, so a nightly CI run does not flag a person. Days and hours are in the dashboard time zone.

- **Parallel sessions:** for each day, the highest number of sessions in a turn at the same time for at least one minute. Geared shows the median and the highest of these daily peaks. The minute keeps out short internal threads, such as the one that the Codex terminal UI starts next to each session.
- **Agent hours:** the time that at least one session of the person was in a turn. A turn starts at a human prompt and ends at the Stop hook, or at the last event before the next human prompt. Geared cuts a turn at midnight.
- **Human hours:** the human segments of the turns, merged over the parallel sessions of the person (see "Human hours"). The keyboard time that Claude Code measures is a detail next to it.
- **Agents waiting:** the time from the end of a turn to the human action that answers it, for waits of 15 minutes or less (see "Human hours").
- **Short prompts and approvals by hand:** for each agent hour.
- **After hours:** sessions that started before 8:00 or from 19:00, or on a Saturday or Sunday.
- **Long days:** days with more than 10 agent hours.

The people page has one row for each person, under a total row for each team. The person page shows the period and each of the last 8 weeks. A week ends at local midnight.

The Codex terminal UI starts an internal thread with its own conversation ID and no marker. That thread counts as one more interactive session in the session and after-hours counts.

### Human hours

A human hour is time when an agent needed a person, plus a short time of attention after each human action. `Geared.Analytics.Timing` has the rules, and every page reads the same rules:

- **Human actions:** the prompt of a turn when a person started it, the decisions by hand and the interrupts inside the turn. A prompt that an agent started is not a human action: a subagent hand-back, a message from another session, a task notification, or a prompt after a turn that ended with a session cron.
- **Agent running:** from the first human action of a turn to the end of the turn, but only until 15 minutes after the last human action in the turn. A turn of 45 minutes without input after its prompt gives 15 minutes.
- **Wait:** from the end of a turn to the human action that answers it: the next prompt when a person started it, or the end of the session, whichever comes first. A wait of 15 minutes or less counts in full. A longer wait is time away and adds nothing. A wait before a prompt that an agent started has no answer, so it adds nothing.
- **Union:** the human time of a person is the union of these segments over all their sessions, so it can never be more than the wall-clock time. The human time of a team is the sum over its people.

Both rules use the same limit of 15 minutes: a person counts as present for at most 15 minutes without an action. The limit is the same as the WakaTime default. No study validates it, so the attention page also shows the human hours with a limit of 5 and of 30 minutes, from the same turn rows. Claude Code sends an `idle_prompt` notification after about 60 seconds without typing. The attention page shows the share of the counted waits of Claude Code sessions with hooks that had this notification.

The session end closes the last wait for Claude Code, Codex, Cursor and Gemini CLI, when it comes within 15 minutes. Codex also ends a session after 30 minutes idle, so that end adds nothing. The wait includes the review of the agent output, because no hook shows when the review stops.

Limits:

- A prompt after a turn that ended with a session cron counts as started by the agent, because the cron can have started it. With a cron that stays scheduled, every later prompt of the session is agent-started, so the session loses its waits and the in-turn time of those prompts. The turn classes use the same rule.
- An interrupt or a decision by hand is the only evidence that a person is present inside a turn. A person who watches a long turn without acting counts for 15 minutes after the last action.
- The even split of an instant across parallel sessions is a guess.

Planned work, not built yet:

- **Approving:** time from a `PermissionRequest` hook to the decision by hand of the same tool, as a node of its own above Agent running. Approval time would also leave the agent hours. It needs a real capture of a Claude Code session with `PermissionRequest`, a `permission_prompt` notification and a hand `tool_decision`, and a Codex session with a hand decision, to confirm the order, the gap and the `User` casing. Until then, approval time stays in Agent running, and the page shows the count of approvals by hand.
- **Traces:** the Claude Code span `claude_code.tool.blocked_on_user` gives the approval wait directly. Geared does not accept `/v1/traces` yet, and the span needs the same capture first.

## Turn classes

The people page shows how each team works with its agents: the share of human turns in each class. This is a description, not a score. No study validates these rules yet, so the page always shows the unclassified share.

The client computes fixed features of each prompt on the machine and sends no text (see "The Geared client"). Geared adds what it knows about the turn:

- The end of the turn before.
- Decisions by hand, also plan decisions.
- Interrupts, the permission mode and permission waits.

Then one rule table, `Geared.Analytics.TurnClasses`, gives each human turn one class. Geared classifies when a page reads the turns, so a change of the rules applies to all history at once. The page shows the version of the rules. This is version 2. Version 2 has the same rules as version 1 and adds the labels (see "Labels"). `TurnClasses.classify/2` keeps the rules of each version, so version 1 gives the same classes when a later version changes a rule. The first rule that matches gives the class:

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

Privacy rules:

- A team cell needs at least 5 people and 50 human turns (see "Minimum group"). Else it shows "Fewer than 5 people" or "Fewer than 50 turns". These cells need 5 people for every viewer, also for an admin (see "Known limits" in "Minimum group").
- The page shows no total over the teams, so a hidden team cannot come from a subtraction.
- The page shows no class mix of a person and no order by a class. A member sees only their own turns, so their team cells show no numbers.

### Labels

No study validates the rules, so a person can label some of their own turns on the page `/labels`. This is optional.

- The page lists the last 40 turns of the person in the last 14 days, with what Geared knows of each turn: the own text length, the paste ratio, the short reply, the structure flags, the command, the plan mode and the turn before. Geared has no text of a prompt.
- The person selects the class that they meant and saves it. Only then does the page show the class of the rules, so the rules do not steer the label.
- A person can label only their own turns. Geared finds them in `session_turns` by the email of the login, also when the person sends a forged session or time. A session whose person is an account ID and not an email cannot get labels.
- `turn_labels` stores the session, the start of the turn, the person, the label, the class of the rules and the version of the rules. A second label of a turn replaces the first. "Delete my labels" deletes all labels of the person.
- The page compares the labels of version 2 with the rules for the teams of the viewer, for the turns of the last 90 days. It shows each class of the rules with the number of labels and the share with the same class. A class needs 5 people and 50 labels (see "Minimum group"). The page shows no total and no person.

## Flow charts

Geared draws three flows as Sankey charts (`GearedWeb.Viz.sankey/1`). Each chart has columns of nodes. Every flow goes through every column, so each column adds up to the total. A flow that ends early goes on through a light "carry" node, for example "Not merged". Waste and escape nodes are orange. Each chart has a table view with the values.

### Cost flow

The overview and the person page follow all spend of the period in dollars (`Geared.Analytics.CostFlow`):

1. All spend: the cost of all model requests.
2. A breakdown that you select: work type (code, research, operations, reading or chat), team or agent. The team breakdown follows the minimum group: the spend of the small teams goes to "Other teams", and without a large enough "Other teams" the team breakdown is not there (see "Minimum group"). A breakdown by thread is not there, because it made the query about twice as slow (see `docs/rollups.md`).
3. The outcome of the main session: merged, pull request open or not synced, pull request closed, a commit without a pull request, code with no commit, or other work with no commit. The cost of a session is split evenly across its pull requests.
4. After the merge: still in the default branch, rewritten within 30 days, reverted, or not measured yet.

Waste needs the intent to write code:

- A code session with no commit. A session is code when it committed or edited files.
- A pull request closed without a merge.
- A reverted pull request. A revert wins over the survival check.
- The share of added lines that are no longer in the default branch at the last survival check of at most 30 days after the merge. A pull request with only a later check is "not measured yet".

A research, operations, reading or chat session without a commit is not waste. A line above the chart gives the waste in dollars and as a share of all spend. Each waste node links to the page `/waste`, which lists the sessions of that node for the same period and filters, the largest first. The `/waste` page follows the minimum group as the other pages do.

### Slip flow

The outcomes page follows the agent pull requests of the period (`Geared.Analytics.SlipFlow`). A pull request counts when one of its links is in the period. Direct pushes are not in this chart.

1. Agent pull requests.
2. First pass (no commit after the pull request opened), follow-up commits, or not known.
3. Merged, closed, or open (also not synced).
4. The checks on the merge commit: passed, failed or none.
5. Reached production or not yet, for a repository with a successful production deployment. Other repositories have no deployment data.
6. Held, reverted, rolled back (also a failed deployment) or escaped by failed checks, by the escape rule of the repository (see "Escape rate"). Failed checks on the merge commit are an escape only under the merge rule.

The end nodes of an escape are orange, so they add up to the escapes in the line above the chart. A toggle changes the width from a count of pull requests to their cost, with the session cost split evenly across its pull requests.

### Attention flow

The attention page (`/attention`) follows the human hours of the period (`Geared.Analytics.AttentionFlow`). The unit is the human hour of the overview at every column, so the first column is the same number as the human hours of the Leverage answer.

1. Human hours: for each person, the time with at least one human segment, added over the people (see "Human hours"). The flow and the overview read the same segments, so the first column is always the human hours of the overview.
2. Activity:
   - Agent running: the time inside a turn, until 15 minutes after the last human action in the turn. A person can leave the desk during a turn, so this value can still be too high. The page also shows the in-turn time without the limit, as an upper bound.
   - Steering, Relaying or Other: the wait after a turn, up to 15 minutes, goes to the human action that ends it, by the group of the class of the next prompt (see "Turn classes"). Other is a neutral class, or a wait that the end of the session closes. A wait whose prompt is after the end of the period gets the class of that prompt. The wait includes the time that the person reads and checks the agent output, because no hook shows when the review stops. Relaying comes from the shape of the prompt, so it is a heuristic.
   - Approving: Geared collects no time blocked on an approval yet. So this time stays in Agent running, and the page shows the count of approvals by hand.
3. Session: delivered (a merged agent pull request or a direct push of the session or its Codex threads, at any time), committed only, or no commit.
4. Outcome: the hours of a delivered session split evenly across its deliveries, clean or escaped by the escape rule of the repository. The other hours go on as "No delivery".

The priority rule for parallel sessions: at each instant of the human time of a person, the activity is the highest of Steering, Relaying, Other and Agent running, in this order. The instant goes to the sessions with that activity, split evenly. So no hour counts twice. The even split of a tie is a guess.

Above the chart, the page shows the human hours with a limit of 5 and of 30 minutes, Agent running without the limit, and the share of the counted Claude Code waits with an `idle_prompt` notification.

Autonomous sessions use no human hours, so they are not in the flow. A line above the chart gives their agent hours and their deliveries.

Below the chart, the page shows the escape rate of the delivered sessions in bands of their relay share: relay turns divided by steering and relay turns in the period. This is a correlation, not a cause.

Privacy: the flow needs 5 people and 50 human turns in the period, as the turn classes do. Each band of the relay share needs the same. When one band is too small, the page shows no band, so no band comes from the others and the total. The page is for teams only. It has no view for one person.

### Session anatomy

The session page shows the whole session on one time axis (`Geared.Analytics.SessionAnatomy`). Each lane is one kind of activity:

- **Steering, Relaying and Other:** the waits before the next human action, by the class of the next prompt. A wait that the end of the session closes is Other.
- **Agent running:** the time inside a turn until 15 minutes after the last human action. The rest of the turn shows as a faint bar: the upper bound, which is not counted.
- **Approvals:** the decisions by hand, as markers, because Geared has no time for an approval yet.
- **Subagents:** each subagent from its start to its stop, and each Codex thread of the session.
- **Tool calls:** one lane for each of the 6 most used tools and one for the others. A call runs from its end minus its duration to its end.
- **Commits and pull requests:** each commit with its short SHA, and the link, the merge, the close and the revert of each pull request. A merge also gives the share of its lines that are still in the default branch at day 30. A fact after the end of the session shows below the chart with its date.

The human lanes come from the same human segments as the human hours, so their sum is the human time of the session. The axis fits the whole session, and a bar is at least 2 px wide. Marks of one lane that would touch on the screen merge into one mark, and its tooltip gives the count. Every mark has a tooltip, and the table view lists every mark with its start and duration. The page follows the access rules of the session page: a member sees only their own sessions.

## Cost charts

Four charts answer where the money goes, what it buys and when the agents run (`GearedWeb.CostViz`). Each chart has hover tooltips and a table view.

### Spend waterfall

The overview and the person page show the spend of the period as steps, above the cost flow (`Geared.Analytics.CostFlow.waterfall/2`). The steps come from the same rows as the cost flow, so the two charts always agree.

1. All spend.
2. Minus the waste, in orange: code with no commit, pull requests closed, reverted, and rewritten within 30 days.
3. Minus other work with no commit, in gray: research, operations, reading and chat. This spend is not waste.
4. Minus the spend whose outcome is not known yet, in gray: a pull request that is open or not synced, a commit without a pull request, and a merge that Geared did not measure yet.
5. The end: the spend still in the default branch.

Each waste step links to the same `/waste` list as the waste node of the cost flow.

### Cost and quality

The outcomes page has one dot for each agent, model or repository (`Geared.Analytics.CostQuality`). A selector changes the unit. The page fits this chart better than the usage page: the escape rate and the cost of each pull request are already on it, so the agent and repository dots need no new query.

- Across: the cost per delivery. A delivery is a merged agent pull request of the period. The cost is the cost of all pull requests of the unit (merged, closed and open, each with its share of the session cost), divided by the deliveries.
- Up: the escape rate, by the escape rule of each repository (see "Escape rate").
- Dot area: the deliveries.
- A pull request counts for the model with the most spend in its sessions in the period.
- A unit with fewer than 10 deliveries, or without cost, is listed below the chart and not plotted.
- The dashed lines are the medians of the plotted dots, and need at least two dots. They split the chart into "cheap and safe", "costly but safe", "cheap but risky" and "costly and risky". A dot at a median is on the cheap or the safe side.
- The pull requests are those of the slip flow, so the dots add up to its escapes. Direct pushes and spend without a pull request are not in this chart.

Agents, models and repositories are not people, so a dot needs no minimum group. A team view follows the minimum group of the page.

### Budget burn-up

The usage page shows the spend of the current calendar month against the budget (`Geared.Analytics.Burn`). The month and its days are in the dashboard time zone, as for the budget alerts.

- The budget is the setting of the one team of the view, or the setting for all teams. A view of some teams, but not all, has no budget. The budget covers all agents, so this chart ignores the agent filter.
- Forecast: the average daily spend of the last 7 full days, for each day left in the month. The band goes from the lowest to the highest of these 7 days.
- A day is far above normal when its spend is more than twice the median of the 14 days before it, and more than that median plus 3 times the median absolute deviation of those days. A day after 14 days with a median of zero is not marked. An orange dot marks such a day.
- The month is a total over the teams of the view, so it follows the minimum group of the month.

### Activity calendar

The usage page shows agent time and human steering time by weekday and hour of day, in the dashboard time zone (`Geared.Analytics.ActivityCalendar`). A switch changes the layer. Each layer has its own color, darker for more hours.

- Agent time: for each session and hour, the time from its first to its last row in that hour. All sessions count, interactive and autonomous. Parallel sessions add up.
- Human steering: the waits before the prompts, from the end of a turn to the human action that answers it, when the wait is 15 minutes or less (the wait segments of `Geared.Analytics.Timing`). The time while the agent runs is not in this layer, because the agent layer has it. Parallel sessions of one person count once in each hour.
- A line under the chart gives the share of agent time on Saturday, Sunday, and before 08:00 or from 20:00 on the other days.

The calendar follows the minimum group of the page. It has no view for one person. The minimum group applies to the whole view, not to each cell, so one cell can hold the time of one person.

## Parallel sessions and practice drivers

### Parallel sessions

The team view of the people page (`/people?view=team`) shows a chart: each dot is one team in one week. The x axis is the average number of sessions that run at the same time while a person is active. The y axis is Leverage. The color is the escape rate of the deliveries of the team week, in four bands of one hue. A smoothed trend with its 95% band shows from 20 team weeks with a delivery.

- **Run time:** a session runs during its human segments: from the first human action of a turn to its end, for at most 15 minutes after the last human action, and through the wait after the turn when the wait is 15 minutes or less (`Geared.Analytics.Timing`).
- **Active time:** a person is active while at least one of their sessions runs.
- **Parallel sessions of a team week:** the run time of all sessions of its people divided by their active time. It is 1 when each person works in one session at a time, and 2 when each person always has two sessions that run.
- **Trend:** a local linear smoother with tricube weights over 75% of the points, and a band from 200 bootstrap samples of the team weeks.
- **Minimum group:** a small team week has no dot (see "Minimum group"). A team week without a delivery has no Leverage, so it has no dot.

Limit: a session stops running 15 minutes after the last human action in it, also when its turn goes on. So a person with long turns in the background shows fewer parallel sessions than they run. On the demo data, the cap cuts 13% of the turn time, and on the scale data 35%, because almost all synthetic turns are longer than 15 minutes. The share on real data is not measured.

The supervision load counts a different number: the daily peak of sessions in a turn at the same time. The internal thread of the Codex terminal UI is a session without a marker, so it adds a little run time.

### Practice drivers

The page `/drivers` shows which practices go with better outcomes. Only admins and leads can open it, as for the team views of the people page. A lead sees their own teams.

Each cell is the Spearman rank correlation of one practice and one outcome over the team weeks of the period (4, 13 or 26 weeks, the default is 13), with a 95% interval from the Fisher transform with the variance 1.06 / (n - 3). Click a cell to see the team weeks behind it. The page says "Correlation, not proof".

- **Outcomes:** Leverage, Cost and Slip of each team week, with the rules of the overview.
- **Practices:** the share of human turns in plan mode, the MCP servers that each session used (tool names `mcp__<server>__…`), the share of tool approvals by a rule, the relay share of the steering and relay turns (see "Turn classes"), the median own length of the prompts (as the bucket of the client) and the parallel sessions. The plan mode, relay and prompt length need 50 human turns in the team week.
- **CLAUDE.md size:** not collected. The client sends only a hash of `CLAUDE.md`, so the row says "Not collected".
- **Color:** blue for a positive correlation, magenta for a negative one, three steps each by the size of rho. A positive correlation is not good or bad: a higher Cost is worse, a higher Leverage is better.
- **Blank cell:** fewer than 30 team weeks with both values, no variation, or an interval that includes 0. The cell shows n.

Limits: the weeks of one team are not independent, so the interval is too narrow. A third factor, such as the kind of work or the size of the team, can drive both values. Data from OpenTelemetry alone has no turn features, so its plan mode, relay and prompt length rows stay blank. The demo data has 4 teams and 28 days, so the page shows "Not enough data".

## Changes: before and after

The changes page answers the question "did the change help?". Examples: "we switched the default model to Opus 5.5 on the 3rd", "we rolled out CLAUDE.md v2", "team Platform started using the review skill".

A change has a date and time, a title, an optional note and a scope. The scope is all teams or one team. A change can also name one repository, but the repository is only a label: the numbers cover the whole team. Enter the time in the dashboard time zone (`GEARED_TIMEZONE`).

Who can do what:

- **admin:** adds and removes changes for all teams or for any team.
- **lead:** adds and removes changes only for one of their own teams. A lead cannot add a change for all teams.
- **member:** reads the changes.

Everybody sees the changes for all teams and the changes of their own teams. The comparison of a change for all teams covers only the teams of the person.

### The comparison

Geared compares two windows of the same length: the days before the change and the days after it. Choose 7, 14 or 28 days. The default is 14 days. The numbers come from the same functions as the other pages:

- Leverage, Cost and Slip (escape rate), from the overview totals.
- Cost per session and active people.
- Code survival of the agent pull requests that merged in each window.
- Time to merge and commits after open, for agent and for human pull requests, as in the Slip answer.

Each row shows the value before, the value after, the change and the sample size of each window. A share (escape rate, survival) changes in percentage points. The other numbers change in percent.

Rules:

- **Cut at now:** the after window never goes past now. When the after window is not complete, the before window gets the same length, and the page says how many days the windows cover.
- **Full data:** when the data does not cover the whole before window, the page shows no comparison. The home page uses the same rule.
- **Minimum sample:** a change shows only when both windows have at least 10 sessions (cost per session, active people), 5 deliveries (Leverage, Cost, Slip) or 5 pull requests (survival, agent and human numbers). Below this size, one session or pull request can move a number by 10% or more. The page then shows "Sample too small".
- **Same age for survival:** older merges had more time to lose lines. So Geared compares survival at one age after the merge: the oldest age where both windows reach the minimum sample.
- **Escape rate:** recent merges had less time for a revert, so the escape rate of the after window can be low at first. The page says so.
- **Overlap:** when another change falls inside the windows, the page shows a warning. Two changes overlap when one of them is for all teams, or when both are for the same team.

The comparison shows what changed in the same period. It does not show that the change caused it.

### Change impact by week

Below the comparison, the page shows the weekly Leverage, Cost and Slip of the team of the change against a comparison group: a difference in differences. Without enough comparison teams, the page compares the team with its own weeks before the change. Each metric has its own chart, and the card says which method each metric uses.

- **Weeks:** 7-day weeks from the time of the change, at most 6 before and 6 after it. Only complete weeks count. A week after the change must end before now, and a week before it must start after the first data.
- **Teams with the change:** the team of the change. For a change for all teams, all the team weeks that you may see.
- **Comparison teams:** the other teams that you may see, without the teams that have their own change in these weeks. A lead gets no numbers of a team outside their teams. A change for all teams has no comparison teams.
- **Team weeks:** the numbers of each team in each week come from the same rules as the overview (`Geared.Analytics.TeamWeeks`). A small team week is not in the means (see "Minimum group").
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
- **Skills that stay in the context:** Geared cannot tell if a session used a skill. So this estimate is the cost to carry each loaded skill through the later requests of its session. Claude Code reports the size of the Skill tool result, not the size of the skill text. In local transcripts, the median Skill tool result has 118 characters and the median skill text has 5,030 characters. So on real Claude Code data this estimate is almost zero, and only the demo data shows a real amount.
- **Large tool outputs:** an output of 40 KB (10,000 tokens) or more is large. Geared assumes that a subagent reads the output and returns a 2,000-token answer. The estimate is the cost to carry the rest through the later requests of the session.

A skill or a tool output stays in the context for each later request that has at least the context of the first request after it. A request with a smaller context is a subagent or a session after compaction. No request carries more tokens than its cache reads. Claude Code sends the requests of a subagent with the session ID of the parent. When a subagent reads a large output, the main requests after it also count as carrying it, so the estimate can be high.

The rules overlap: a request in a long session can also carry a skill. Do not add the estimates of the rules. The total on the context page counts each request once, at its largest estimate.

The thresholds come from local Claude Code transcripts: the median session has 2,500 output tokens and 7 tool calls, and the median first request has 48,000 tokens of context.

## Demo data

`priv/repo/demo_seeds.exs` makes 28 days of synthetic data for 4 teams and 22 people, through the same ingest paths as real data. About 15% of the sessions are autonomous. One person runs 4 to 6 sessions in parallel, one person works in the evening and on weekends, and some people stopped two weeks ago. A seat is idle only after 30 days without use, so their seats still count as active. The data also has three changes. Platform moves to Sonnet 5.5 12 days ago, and its cost per request goes down by half. Growth starts to use a review skill 6 days ago, and opens more pull requests. A CI change for growth has no effect and shows the overlap warning. It also makes sessions for each savings rule: small sessions on Opus, very long sessions, a large skill and a tool with large outputs. It also adds direct pushes, and production deployments for `acme/api` and `acme/web` with a failed deployment, a revert and a rollback. Each Claude Code session sends its installed skills: project skills for each team and personal skills for each person. Growth adds `pr-review` with the review skill change and runs it in 70% of its sessions. `legacy-release` and `ios-build` are installed and never run. Use a separate database:

```sh
GEARED_DEV_DB=geared_demo mix ecto.create
GEARED_DEV_DB=geared_demo mix ecto.migrate
GEARED_DEV_DB=geared_demo mix run priv/repo/demo_seeds.exs
GEARED_DEV_DB=geared_demo GEARED_GITHUB_TOKEN=unused PORT=4001 mix phx.server
```

### Sample data

An admin can load the same data into a new instance, to see full pages before their own data arrives:

1. Open the setup page.
2. Click "Load sample data". The button shows only while Geared has no data. The load took 16 s in the container.
3. To remove the data, click "Remove sample data" in the bar at the top of each page. The removal took 0.1 s.

The rules:

- `Geared.SampleData` runs `priv/repo/demo_seeds.exs` in one transaction. The transaction locks the data tables, so no other row arrives during the load, and every row in them at the end is sample data. A load that fails leaves nothing.
- Geared keeps the keys of the sample rows in the `sample_data` table: the session IDs, the IDs of the rows in the tables without a `session_id` column, and the seat counts.
- The removal deletes the rows of the sample sessions in each table with a `session_id` column, rollup rows included, and the rows with the kept IDs in the other tables. Rows that arrived after the load stay. A seat stays when an admin changed its count.
- While the sample data is loaded, each page shows a bar that says so. The setup page does not count the sample sessions as the first event of an agent.
- The weekly digest and the budget alerts do not mark the sample data. Remove it before you turn them on.
- The sample repositories are `acme/*`. A GitHub sync while the sample data is loaded can add pull requests of these repositories that the removal does not know. Remove the sample data before you set `GEARED_GITHUB_TOKEN` and sync.

## Scale

`priv/repo/scale_seeds.exs` makes the data of a large company: 200 people in 15 teams, 180 days, and 3 to 8 sessions for each person on each working day. OpenTelemetry goes through the ingest path. The hook rows come from the same functions as the hook endpoint. Use a separate database:

```sh
GEARED_DEV_DB=geared_scale mix ecto.create
GEARED_DEV_DB=geared_scale mix ecto.migrate
GEARED_DEV_DB=geared_scale mix run priv/repo/scale_seeds.exs
GEARED_DEV_DB=geared_scale mix run --no-start priv/repo/scale_bench.exs
```

The seed makes these rows. On a laptop with 10 cores, it took 4 min, and 6 min more to sort the tables by time:

- 119,793 sessions.
- 13.3 M events: 4.5 M tool results, 4.5 M hook tool sizes, 2.2 M model requests, 1.2 M turn ends and prompts from the hook, 480,000 prompts, 180,000 commits, 120,000 configuration fingerprints, 73,000 permission decisions and 39,000 pull request links.
- 320,000 metric points and 440,000 payloads.
- 39,000 agent pull requests, 3,000 human pull requests, 10,500 direct pushes and 3,900 deployments.

The database is 8.8 GB, and 10.5 GB with the indexes and the session facts. The events table is 8 GB of it.

`priv/repo/scale_bench.exs` times the data loading of each page. The timings and a design for faster pages are in `docs/rollups.md`. At this size, most pages take seconds, and some pages pass the 15 s query timeout at 90 and 180 days.

Geared sets `work_mem` to 64 MB for its database connections, so Postgres keeps the sorts of the pages in memory. Each connection can use this amount for each sort, so make sure that the database server has the memory for the pool size (10 connections by default).

Geared sets `work_mem` to 64 MB in the startup packet when it connects. PgBouncer refuses a startup parameter that it does not know, so set `ignore_startup_parameters = work_mem` in `pgbouncer.ini`. PgBouncer then ignores the value, so also set it on the database role: `ALTER ROLE geared SET work_mem = '64MB'`.

## Minimum group

A team view must not point at one person whom the viewer cannot see. Two settings in `config/config.exs` set the minimums:

- `config :geared, :min_group_size`: the minimum number of distinct people in a team cell. The default is 5. A cell with fewer people shows "Fewer than 5 people" instead of numbers. The text uses the configured number.
- `config :geared, :min_group_turns`: the minimum number of human turns for a share of turn classes. The default is 50. A cell with fewer turns shows "Fewer than 50 turns".

The people of a team are the distinct people (`user.email`, else the account ID) with a session of the team in the period of the view, after its agent filter. A session without a person adds no one, so a team with only such sessions has 0 people. A team on the team filter without a session in the period also has 0 people, because its pull requests can still count. A team with a delivery or a resolved pull request in the period, but without a session in the period, also has 0 people. So for a member and in the digest, it is a small team on every page, the same as on the overview.

A team number never shows a person whom the viewer cannot already see on a person page. So a group shows its numbers when it has 5 or more distinct people, or when the viewer may see every person of the group on a person page. The viewer is the person who is logged in. The roles decide which person pages the viewer may see (see "Roles"):

- A member sees only their own person page. A group whose only person is the member shows its numbers. A group with one other person or more keeps the minimum of 5 people. The member counts as one of the 5.
- A lead sees the person pages of the people of their teams. A lead sees only the data of their teams, so a lead sees all team numbers of their teams, also of a small team.
- An admin sees all person pages, so an admin sees all team numbers.
- An install without people has no login, and every visitor has the access of an admin. So every visitor sees all team numbers.
- A group with 0 people stays small for a member, because its data can come from other people.
- The digest and the budget alerts go to Slack. They have no viewer, so they keep the minimum of 5 people.

The rules, in `Geared.Analytics.Privacy`. "Small" means fewer than 5 people, and not only people whom the viewer may see:

1. A breakdown by team shows "Fewer than 5 people" for each small team. When these small teams together are not small, one more row, "Other teams", shows their combined numbers. A person in two small teams counts once.
2. No differencing. A total over teams shows only when no team is small, or when the small teams together are not small. Else the total minus the teams that show would give the numbers of the small teams, so Geared hides the total. For example, a member of two teams sees no total when the other team has one person, but a lead of the same two teams sees the total.
3. The team filter, the digest of a team and the comparison of a change for a team show a total over their teams. Rule 2 applies to them. So a small team shows no numbers on its own, and the view of all teams shows no total while one small team is alone.
4. The agent filter shows a total over one agent. The view of all agents minus this view gives the other agents of the same teams, so they are a total too. Rule 2 applies to both totals. So an agent view shows a notice when the other agents of its teams are a small group, for example one person on Codex in a team that uses Claude Code. A team that uses only one agent has no other agents.
5. A view for one person shows as before: the person page for leads and admins, and the own data of a member. The role rules decide who sees it.

Where the rules apply:

- **Overview:** the rows by team, with "Other teams". When the total is hidden, the page shows a notice and the leverage map instead of the three answers, the modes, the attention, the work types, the spend flow and the findings. The change from the previous period shows only when the previous total is not hidden.
- **Leverage map:** each week on its own. A team with fewer than 5 people in a week has no dot, and the small teams together get an "Other teams" dot when they are large enough.
- **Change impact, parallel sessions and drivers:** each team week on its own. A small team week has no numbers, and these views have no "Other teams" group.
- **Usage, context and cost, delivery, outcomes, configurations and permission prompts:** the whole page shows a notice instead of numbers when rule 2 or rule 4 hides its total. The notice links to the same page for each team that the viewer may choose. The cost by team on the usage page follows rule 1 and lists a small team last, so its place does not compare its cost.
- **People page:** the rows by team and the team rows of the supervision load follow rule 1. The count of active people and the chart of active people per week are a total over the teams of the view, and rules 2 and 4 apply to them. Only a lead or an admin opens this page, and they may see every person of the page. So these rules hide no number on this page today. The habit bands and the turn classes keep their cell rules. The rows of each person stay, because leads and admins may see them. The table of Leverage, Cost and Slip by person and the person map follow the role rules, not the minimum group. The agent fleet is a total over the teams of the view, so rules 2 and 4 apply to it.
- **Weekly digest:** the digest of a team, or of all teams, says "Fewer than 5 people" instead of the three answers when rule 2 hides its total. It then has no findings.
- **Changes:** the comparison shows a notice when the before or the after window is hidden.
- **Skills:** the team columns of the adoption grid follow rule 1. A skill row shows only when the people who installed or ran the skill are a large enough group for the viewer. A week of the trend shows only when its total over the teams may show. When rule 2 or rule 4 hides the total of the view, the page shows a notice instead of the team numbers, and the own row of the viewer stays.
- **Budget alerts:** an alert of a team goes to the webhook of that team with its spend, also for a small team, because the team sees its own spend. The webhook for all teams is a view of all teams, and rule 2 applies to it for the current month. So an alert of a small team never goes to the webhook for all teams, and the alert for all teams waits while a small team is alone. A small team without its own webhook gets no alert. Early in a month, when few people have sessions, the alerts on the webhook for all teams can wait until enough people have sessions.
- **Settings page:** the spend of each team in this month shows only to admins, because only an admin can open the page. The role rules let an admin see all data.

Known limits:

- **Two periods:** the rules compare the groups inside one period. Two views of different periods can give the numbers of a small group by subtraction, for example the last 30 days minus the last 7 days, when a person joined or left between the two. Geared does not hide a period because of another period.
- **Team rows of an agent view:** rule 4 hides the total of an agent view. The rows by team on the overview of an agent view follow rule 1 for the people of that agent only. A team row of all agents minus the same team row of one agent can give the other agents of that team.
- **Deliveries from earlier sessions:** a delivery or a resolved pull request in the period can come from a session before the period. The person of that session is not one of the people of the team. So a member who is the only person of a team in the period can see the deliveries of another person of the team.
- **Turn classes, the attention flow and the labels:** these cells count people and turns, not the people whom the viewer may see. So they need 5 people and 50 human turns also for a lead, an admin and an install without people.
- **One person with two identities:** Geared counts the email and the account ID as two people. One agent can send `user.email` and another agent only `user.account_id`. Then one person counts twice, and a team can show with fewer real people than the minimum.

A single developer sees all team numbers on their own install, without a login or with a login as an admin. The turn classes, the attention flow, the labels and the Slack digest still need 5 people. To see these numbers on an install for one person, set `GEARED_MIN_GROUP_SIZE` to a lower number, for example `GEARED_MIN_GROUP_SIZE=1`. Then the promise of 5 people does not hold.

## What Geared stores

Geared stores only the OpenTelemetry attributes that it reads. The list is in `Geared.Ingest.Attributes`, with a comment for each key that names the code that reads it. Geared removes every other attribute before it writes a payload or a row, in resource, scope, log, metric point and exemplar attributes, and inside a `kvlistValue`. Examples of removed attributes are `prompt`, `prompt_text`, `response`, `arguments`, `tool_parameters`, `host.name`, `os.type`, `terminal.type`, `user.account_uuid` and `organization.id`.

- The list keeps the person and the team: `user.email`, `user.account_id`, `user.id` and `team.name`. Geared uses `user.account_id` and `user.id` as the person when the agent sends no email.
- For an API error, Geared keeps only the status code (`status_code`, `http.response.status_code`). It removes the error message, because the message is free text. For a tool call, it keeps the error type, for example `ShellError`.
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
  - A hook row keeps only fixed values: lengths, counts, flags, IDs and values from a short list, for example the permission mode, the turn ID, the paste ratio of a prompt and the type of a notification. Geared drops a value that is not in the list of its field. The one exception is the skill list of a session start, which goes to `session_skills`.
- `pull_requests`: one row for each linked pull request and each human pull request of the baseline (`author_kind`), with the title, state, times, line counts, commit SHAs, reviews, verification signals and issue keys from GitHub.
- `direct_deliveries`: one row for each agent commit that reached the default branch without a pull request.
- `deployments`: one row for each GitHub deployment to a production environment, with its commit, its latest status and the time of its success.
- `delivery_production`: the first successful deployment that contains each delivery, and the escape of the delivery.
- `turn_labels`: the opt-in labels of the turn classes (see "Labels").
- `metric_points`: one row for each metric data point, histograms included, with a common `measure`: `lines_added`, `lines_removed`, `commits`, `pull_requests`, `edits_accepted`, `edits_rejected`, `agent_seconds` and `human_seconds`.
- `session_skills`: the installed skills of each session start, one row for each session and skill list: the names, the scopes and the folder names (see "Skills"). The skills page reads this narrow table, not the `session_config` rows of the large `events` table.
- `session_facts`: the agent, the team, the person and the first time of each session, from its raw rows. Each insert of raw rows adds the facts of its sessions. The pages read the team and the person of a session from here, also after retention deleted its raw rows.

The OTLP and hook endpoints need an ingest token after the first token exists. Before that, they have no authentication. Do not expose Geared to the internet without tokens and people. Geared does not redirect to HTTPS. Put TLS on a proxy in front of Geared, and set `PHX_HOST` to the public host name.

## Retention

By default, Geared keeps every raw row. An admin can set a limit in days on the settings page. The minimum is 32 days, because a budget alert needs the spend of the whole calendar month.

When a limit is set, Geared deletes old raw rows once an hour:

- `events`, `metric_points` and `session_skills` with a `time` before the limit, in batches of 10,000 rows.
- `otlp_payloads` that Geared received before the limit and that have no rows left.

Geared keeps these rows at every age:

- The `pull_request` and `commit` events. They link sessions to pull requests, and the GitHub sync reads them to know which pull requests an agent made.
- `pull_requests`, `pull_request_survival`, `direct_deliveries`, `deployments` and `delivery_production`.
- `session_facts`, so an old pull request keeps the team and the person of its session.

The pages read the raw rows. A range that starts before the limit shows only the rows after the limit, with the label of the full range. What each page can still show for a period before the limit:

- **Overview, person page and digest:** the merged changes, survival, rework, rejected pull requests and escapes, by team. Human hours, spend, attention and work types are not there, so Leverage and Cost are not correct for that period. A change from the previous period shows only when the data covers the whole previous period, so a limit of 60 days or less hides the change of the 30-day range.
- **Outcomes:** the pull requests, the merge rate, the review numbers and the survival. The cost of a pull request and the spend by issue key are not there.
- **Delivery:** the pull requests, the direct pushes and production. The sessions, the cost and the hook coverage are not there.
- **Changes:** a comparison reads up to 28 days before and 28 days after a change. A change that is older than the limit minus 28 days has only the pull request numbers.
- **Configurations:** reads the last 90 days. A limit under 90 days shows fewer sessions.
- **People:** the seats read the last 90 days. The supervision trend and the Leverage, Cost and Slip trend of a person read the last 8 weeks.
- **Usage, context and cost, skills, permission prompts and session pages:** nothing.

On the scale data (see "Scale"), a limit of 90 days deleted 6.6 M events and 160,000 metric points in 77 s. Postgres reuses the space of deleted rows for new rows, so the database file does not get smaller after the first delete. It stops growing when the deletes keep up with ingest. Run `VACUUM FULL` to make the file smaller. It locks the tables while it runs.

## Pages

- **Overview (`/`):** three answers for the period. Leverage: agent deliveries (merged pull requests and direct pushes) of interactive sessions per hour of human attention, and how many reached production in the repositories with deployment data. Cost: agent spend per delivery, and the share of spend in sessions without a commit. Slip: the escape rate of the deliveries, with the rule that applies, then code survival, follow-up commits and pull requests closed without a merge. Each answer has one sentence, the change from the previous period and a caveat when the data is incomplete. Below: the sessions, spend and merged changes of interactive and autonomous sessions, human attention (short prompts, approvals by hand, and the time agents wait for a person after the Stop hook), what the sessions did (code, research, operations, reading or chat, from their tool calls), the leverage map (each team at its human hours and deliveries for each of the last 4 weeks, with rays for the ratios), the spend waterfall and the cost flow (all spend followed to the code that is still in the default branch, with the waste in orange, see "Cost charts" and "Flow charts"), the numbers by team, and "trim" findings that point at something to change. The team numbers and the total follow the minimum group (see "Minimum group").
- **Context and cost (`/context`):** what the money pays for (context read again, context written, new input and output, split from the reported cost by list prices), the cost per request by session age, what fills the context (bytes of tool output for each tool), the skills that the agents loaded with their size, and the savings estimates (see "Savings estimates").
- **Skills (`/skills`):** adoption of each skill by team with a weekly trend, installed and used skills, the lifecycle of each skill, sessions with a skill against other sessions, and the skills of each person (see "Skills").
- **Configurations (`/configs`):** sessions grouped by their configuration fingerprint, with spend, merged changes and survival for each group of at least 5 sessions.
- **People (`/people`):** Leverage, Cost and Slip for each person in a table that sorts on each column, the map of human hours and deliveries for each person, active people per week, paid seats and their use, the session loom of the last 7 days, adoption by team, the habit bands and the coverage of each team in the last 28 days, the turn classes of each team, the supervision load of each team and person, and one row for each person. The team view (`/people?view=team`) has the agent fleet and the parallel sessions against Leverage by team week (see "Parallel sessions"). Only a lead or an admin opens the page. A member goes to their own person page.
- **Person (`/people/:email`):** the Leverage, Cost and Slip of one person, the same three numbers for each of the last 8 weeks, their agent profile, their interactive and autonomous sessions, their supervision load for each of the last 8 weeks, their session loom, their recent sessions and their agent pull requests. A member opens only their own person page.
- **Delivery (`/delivery`):** how sessions turn into commits, pull requests and merges, the lead times, the deliveries of each repository with direct pushes, production and the escape rule, and hook coverage.
- **Usage (`/usage`):** sessions, tokens and cost by agent over time, compared with the previous period. The spend of the month against the budget, the activity calendar (see "Cost charts"), tokens by type, models, cost by team, edit decisions, tool errors, active time, sessions with the highest cost and recent sessions.
- **Changes (`/changes`):** the changes that people marked, the numbers before and after the selected change, and its impact by week against the comparison teams or the weeks before the change (see "Changes: before and after").
- **Drivers (`/drivers`):** the rank correlation of practices and outcomes over team weeks, for admins and leads (see "Practice drivers").
- **Waste (`/waste`):** the sessions behind one waste node of the cost flow, with the waste of each session.
- **Session (`/sessions/:id`):** the anatomy of the session (see "Session anatomy"), then the table of its prompts, model requests, tool calls, decisions and errors, with a running cost.
- **Attention (`/attention`):** the attention flow and the escape rate by relay share (see "Attention flow").
- **Labels (`/labels`):** the opt-in labels of your own turns, and the agreement of the labels with the rules by class (see "Labels").
- **Outcomes (`/outcomes`):** the slip flow (see "Flow charts"), cost and quality for each agent, model or repository (see "Cost charts"), agent pull requests, merge rate, median time to merge, cost per merged pull request and code survival. Agent pull requests next to human pull requests in the same repositories, the verification signals, and the spend by issue key.
- **Permission prompts (`/permissions`):** the tools that people approve by hand, and allow rules that would remove those prompts. Each decision counts once: approved by hand, rejected by hand, rejected by a rule or allowed by a rule. A rule is the configuration or a hook. Stopping a tool call at the prompt (`user_abort`) is a reject by hand. Geared never suggests a rule for all Bash commands.
- **Setup (`/setup`):** the first token, the command for each agent, the first event, the "Load sample data" button, the configuration that keeps telemetry on, the hooks and the data that Geared received from each agent.
- **Settings (`/settings`):** the monthly budget and the Slack webhook of each team, the spend of the current month, a button that sends a test digest, and the paid seats of each agent. Only an admin can open it.
- **Admin (`/admin`):** people, roles, teams and ingest tokens. Only an admin can open it.
- **First admin (`/first-admin/<code>`):** adds the first admin with the setup code from the log. It gives 404 after the first person exists.

## Metric labels

- Cost on a subscription plan is the API-equivalent price, not money spent.
- The dashboard shows a change from the previous period only when the data covers the whole previous period.
- Lines of code are volume, not value.
- Edit accept rate is a signal of tool quality, not of productivity.
- Claude Code reports human and agent time. Codex reports agent turn time only.

## Tests

The tests use no stubs, fakes or mocks. The decisions are in functions that the tests call with real data: rows in Postgres, real files, responses that were recorded from the public GitHub API (in `test/support/fixtures/github`) and real Slack response shapes. Only a thin network layer talks to GitHub, Slack or the Geared server, and the external tests below cover it.

- **Server:** run `mix test`. No test sends a message to Slack or a request to GitHub.
- **Client:** run `cargo test` in `client/`. The tests use a temporary queue folder and a closed port for a server that is down.

The external tests send real requests. They do not run by default.

- **GitHub:** run `mix test --only external`. The tests call the public GitHub API without a token. GitHub allows 60 anonymous requests an hour, and one run makes 12.
- **Slack:** make an incoming webhook for a test channel. Then run `GEARED_SLACK_TEST_WEBHOOK=<webhook URL> mix test --include external`. The channel gets two digests. Without the variable, the test is skipped.
- **Client and server:** start a Geared server. Then run `GEARED_TEST_SERVER=http://localhost:4000 cargo test -- --ignored` in `client/`. If the server has ingest tokens, also set `GEARED_TEST_TOKEN`. The test sends one turn end in the session `geared-client-test`.

## Prototype scripts

The `prototype/` folder has Python scripts that read local Claude Code transcripts in `~/.claude/projects`. They compute session time, human attention, skill context use and the outcomes of pull requests that agents opened. Run them with `uv run prototype/<script>.py`.
