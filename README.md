<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/geared-logo-on-dark.svg">
    <img src="docs/images/geared-logo-on-light.svg" width="240" alt="Geared">
  </picture>
</p>

<h1 align="center">Agents multiply your team.<br>Measure the multiplier. And its cost.</h1>

Geared connects AI coding sessions to GitHub pull requests. See how much your team spends on tokens, how long agents run and how much time developers spend guiding them.

<p align="center">
  <a href="#run-geared-community">Get started</a> ·
  <a href="docs/demo.md">Try the demo</a> ·
  <a href="https://geared.team/docs">Documentation</a> ·
  <a href="https://geared.team">Website</a>
</p>

<picture>
  <source media="(max-width: 600px)" srcset="docs/images/mobile.png">
  <img src="docs/images/overview.png" alt="131 merged PRs, $1,019 in token spend, 501.1 developer hours and 1,343.1 agent hours">
</picture>

*All figures come from a local demo with synthetic data for four teams. [Run the same demo locally](docs/demo.md) without connecting a GitHub account.*

## What did your team ship?

The demo links 134 sessions to 131 merged pull requests (PRs). Geared counts each merged PR once, even when several agents worked on it.

Compare the PRs your team opened with the ones it merged. Each dot below represents one merged PR. Follow a high-cost PR back to the sessions that contributed to it.

![Session cost per merged PR for Claude Code and Codex](docs/images/delivery.png)

## Where did the budget go?

Geared estimates token costs at API list prices. The demo total was $1,018.81. Sessions linked to merged PRs accounted for $217.57. Another $288.77 went to work still in progress.

![Token spend by outcome, including merged PRs, work in progress and code without a commit](docs/images/spend.png)

## How much attention did agents need?

In the demo, agents ran for 1,343 hours. Developers spent an estimated 501 hours working with them. Two agents can run in parallel while one developer supervises both.

Geared counts overlapping sessions once per developer. It applies a [five-minute inactivity limit](docs/attention.md#human-hours) when estimating developer time.

![How developer hours split by activity and session outcome](docs/images/attention.png)

## Run Geared Community

Use Git and Docker Compose v2.23 or later. These commands build Geared from source and start PostgreSQL on your machine.

```sh
git clone https://github.com/geared-team/geared.git
cd geared
docker compose up -d --build --wait
docker compose exec geared bin/setup
```

Open the private link from the last command within 15 minutes. Create your admin account. The local dashboard runs at [localhost:4000](http://localhost:4000).

For [HTTPS with Caddy](docs/installation.md#https-with-caddy), run `HOST=geared.company.com docker compose up -d --build --wait` with your hostname.

### Connect your first agent

<a href="https://geared.team/agents#claude-code"><img src="docs/images/claudecode.svg" width="20" alt=""> Claude Code</a> · <a href="https://geared.team/agents#codex"><img src="docs/images/codex.svg" width="20" alt=""> Codex</a> · <a href="https://geared.team/agents#gemini-cli"><img src="docs/images/geminicli.svg" width="20" alt=""> Gemini CLI</a> · <a href="https://geared.team/agents#cursor"><img src="docs/images/cursor.svg" width="20" alt=""> Cursor</a> · <a href="https://geared.team/agents#opencode"><img src="docs/images/opencode.svg" width="20" alt=""> OpenCode</a>

On macOS, install the Geared CLI with Homebrew.

```sh
brew install geared-team/tap/geared-cli
```

Open **Setup** in Geared. Create a personal token and follow the instructions for your agent. Restart the agent and start a session. Setup confirms when the first event arrives.

Connect GitHub with a read-only token to track merges. [Compare the data available from each agent](https://geared.team/agents).

### Before you invite your team

Each Community installation serves one organization. You control the server, database and retention period. Configure [HTTPS](docs/installation.md#https-with-caddy), [login emails](docs/installation.md#login-emails) and [backups](docs/offsite-backups.md). Review [what Geared stores](docs/data-reference.md#what-geared-stores) and [who can see individual reports](docs/access.md).

## Documentation

| Goal | Guides |
| --- | --- |
| Set up Geared | [Quickstart](docs/quickstart.md) · [Server](docs/installation.md) · [Agents and CLI](docs/agents.md) |
| Understand the numbers | [Reports](docs/reports.md) · [Delivery](docs/delivery.md) · [Attention](docs/attention.md) · [Agent activity](docs/agent-activity.md) · [Charts](docs/charts.md) |
| Run the server | [Operations](docs/operations.md) · [Monitoring](docs/monitoring.md) · [Diagnostics](docs/diagnostics.md) · [Upgrades](docs/releases.md) |
| Contribute | [Local development](docs/development.md) · [Contributing](CONTRIBUTING.md) · [Report a security issue](SECURITY.md) |

## License

Geared Community uses the [Functional Source License 1.1](LICENSE). You can run it for your team and modify it. The license restricts competing commercial products and services. Each version also becomes available under Apache 2.0 two years after its publication.

The [Cloud directory](cloud/LICENSE) has separate terms. The Community image excludes Cloud code. The [Geared CLI](https://github.com/geared-team/geared-cli/blob/v0.6.2/LICENSE) uses Apache 2.0. See [NOTICE](NOTICE) for third-party licenses.
