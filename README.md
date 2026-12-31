<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/geared-logo-on-dark.svg">
    <img src="docs/images/geared-logo-on-light.svg" width="240" alt="Geared">
  </picture>
</p>

<h1 align="center">Agents multiply your team.<br>Measure the multiplier. And its cost.</h1>

<p align="center">
  <a href="https://github.com/geared-team/geared/releases/latest"><img src="https://img.shields.io/github/v/release/geared-team/geared" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-FSL--1.1--ALv2-7c3aed" alt="Community license: FSL-1.1-ALv2"></a>
  <a href="https://github.com/geared-team/geared/actions/workflows/ci.yml"><img src="https://github.com/geared-team/geared/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
</p>

Geared links AI coding sessions to GitHub pull requests. Compare merged pull requests, agent hours, developer time and token costs.

**Geared Community is free to self-host.** You run the server and database on your infrastructure.

[Explore the sample reports](#try-the-demo) without installing the CLI or connecting GitHub.

<p align="center">
  <a href="https://geared.team/agents#claude-code"><img src="docs/images/claudecode.svg" width="20" alt=""> Claude Code</a> · <a href="https://geared.team/agents#codex"><img src="docs/images/codex.svg" width="20" alt=""> Codex</a> · <a href="https://geared.team/agents#gemini-cli"><img src="docs/images/geminicli.svg" width="20" alt=""> Gemini CLI</a> · <a href="https://geared.team/agents#cursor"><img src="docs/images/cursor.svg" width="20" alt=""> Cursor</a> · <a href="https://geared.team/agents#opencode"><img src="docs/images/opencode.svg" width="20" alt=""> OpenCode</a>
</p>

<p align="center">
  <a href="#run-geared-community">Get started</a> ·
  <a href="https://geared.team/docs">Documentation</a> ·
  <a href="https://geared.team">Website</a>
</p>

<picture>
  <source media="(max-width: 600px)" srcset="docs/images/mobile.png">
  <img src="docs/images/overview.png" alt="Home shows 69 merged pull requests, $674.92 in token cost, 299.5 human hours and 801.3 agent hours.">
</picture>

*All screenshots show the same Community demo with 10 developers across 3 teams.*

## Run Geared Community

Use Docker Compose v2.23 or later. See [releases](https://github.com/geared-team/geared/releases) and [image tags](https://github.com/geared-team/geared/pkgs/container/geared/versions).

These commands download the published release and start Geared and PostgreSQL locally.

```sh
mkdir geared && cd geared
curl -fsSLO https://geared.team/compose.yaml
docker compose up -d --wait
docker compose exec geared bin/setup
```

Open the private link within 15 minutes and create your admin account. Geared runs at [localhost:4000](http://localhost:4000).

### Try the demo

Open **Setup** and select **Explore demo**. You can filter 28 days of activity by team and open the sessions behind each pull request.

Select **Exit demo** to return to Setup. Geared [keeps sample data separate](docs/demo.md) from your team's data.

### Connect your first agent

On macOS, install the Geared command-line tool with Homebrew.

```sh
brew install geared-team/tap/geared-cli
```

1. Open **Setup** in Geared and create a personal token.
2. Follow the instructions for your agent.
3. Restart the agent and start a session.
4. Check **Setup** for the first event.

Connect GitHub with a read-only token to track pull requests and merges.

Before you invite your team, configure [HTTPS](docs/installation.md#https-with-caddy), [login emails](docs/installation.md#login-emails) and [backups](docs/offsite-backups.md).

## What data does Geared store?

Geared records token counts, session activity and pull request details. It removes prompt and response attributes from OpenTelemetry data before storage.

You control [how long to keep the data](docs/data-reference.md) and [who can see individual reports](docs/access.md). [See what each agent sends](https://geared.team/data-collection).

## What did your team ship?

The team merged 69 pull requests (PRs) with help from agents. Each dot represents one merged PR. Geared counts each PR once, even when several agents contributed.

![Session token cost per merge for 52 Claude Code changes and 17 Codex changes](docs/images/delivery.png)

## Where did the budget go?

Geared uses agent estimates or API list prices to estimate token cost. Your actual bill can differ because of subscriptions or discounts.

Geared could price 360 of 376 sessions. Their estimated token cost was $674.92. On December 18, token cost reached $64.01. Select **View sessions** to see what drove that day's cost.

![Daily token cost by agent with an average of $22.50 per day](docs/images/spend.png)

## How much attention did agents need?

Agents ran for 801.3 hours. Developers spent an estimated 299.5 hours working with them, including 57.6 hours giving instructions. Geared counts overlapping time once per developer and applies a [five-minute inactivity limit](docs/attention.md#human-hours).

![Human hours by activity and session outcome](docs/images/attention.png)

## Community and Cloud

Both editions include the same reports.

- **Community** runs on your infrastructure. Each installation supports one organization with any number of teams.
- **Cloud** is invite only. Geared runs the server for your team. [Join the Cloud waitlist](https://geared.team/pricing#cloud).

## Documentation

[Server installation](docs/installation.md) · [Agents and CLI](docs/agents.md) · [Reports](docs/reports.md) · [Operations](docs/operations.md) · [Upgrades](docs/releases.md)

## Contributing

[Report a bug or suggest a feature](https://github.com/geared-team/geared/issues/new/choose). To submit a change, read the [contribution guide](CONTRIBUTING.md) and [set up a development environment](docs/development.md).

[Report security issues privately](SECURITY.md).

## License

[Geared Community](LICENSE) uses FSL 1.1. You can run and modify it for your team. The license restricts competing commercial products and services. Each version becomes available under Apache 2.0 two years after publication.

The Community image excludes [Cloud code](cloud/LICENSE), which has separate terms. The [Geared CLI](https://github.com/geared-team/geared-cli/blob/main/LICENSE) uses Apache 2.0. See [NOTICE](NOTICE) for third-party licenses.
