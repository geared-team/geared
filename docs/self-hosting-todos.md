# Geared self-hosting checklist

Review date: 2026-12-27. See the README for current installation and maintenance commands.

Start with one organization per installation, one Geared instance and PostgreSQL. Support one HTTPS address first. Let operators use a separate address for ingestion.

## Verification record

Start with the [local trial](quickstart.md). Use the [operator guide](operations.md), [diagnostics](diagnostics.md) and [monitoring](monitoring.md) for a running server. Review the [recovery rehearsal](recovery-rehearsal.md) and [capacity measurements](capacity.md) before sizing a deployment.

A checked item describes the tested scope. Open items include work that requires a public release or production credentials.

## A. Before the server repository becomes public

- [ ] **A1. Verify third-party licenses for code, fonts, icons and bundled binaries.** The [server license](../LICENSE) and [CLI terms](../NOTICE) are documented.
- [ ] **A2. Review the full public history.** Keep the existing repository private. Review the [publication findings](publication-review.md) before you approve a clean source snapshot.
- [x] **A3. Add SECURITY.md and CONTRIBUTING.md.** Give maintainers a private reporting channel. State which versions receive fixes and how users learn about security updates.
- [ ] **A4. Separate public tests from deployment.** Read-only tests and vulnerability scans run before deployment. Enable branch and environment protection when the GitHub plan permits it.
- [x] **A5. Test the public checkout.** Build and test from a clean clone without private repositories, production credentials or a Geared Cloud account. Document the build without bundled clients.

See [GitHub licensing](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository) and [repository security](https://docs.github.com/en/code-security/getting-started/securing-your-repository).

## B. Before inviting a team to install Geared

### Distribution and setup

- [ ] **B1. Repair the public install path.** Make `ghcr.io/geared-team/geared` public. Follow the [release checks](releases.md) and verify anonymous downloads on both architectures.
- [ ] **B2. Pin each release.** The workflow pins the image digest and CLI manifest. Verify the signed release bundle after the first publication.
- [x] **B3. Separate local and team setup.** Only development and tests allow anonymous use before setup. In team mode, block dashboard access and ingestion until each has its own credentials. Test first boot, restart, removal of the last user and revocation of the last token.
- [x] **B4. Make first setup repeatable.** Create the first admin once. Replace reusable setup links in logs with an expiring, single-use code. Support unattended setup from mounted secrets. Restarting must not restore a revoked role or token.
- [x] **B5. Document both network layouts.** See the [Caddy and reverse proxy examples](installation.md#https-with-caddy).
- [x] **B6. Separate downloads from ingestion.** The application host serves downloads. Caddy limits the dedicated ingestion host to the four telemetry POST paths.
- [x] **B7. Keep telemetry on the selected server.** CLI 0.6.1 preserves a custom server on reinstall and rejects invalid saved settings. Specify the server on first installation.
- [x] **B8. Remove tokens from generated commands.** The generated installer and Homebrew command read the token from standard input. Protect credentials in managed agent configuration files.
- [ ] **B9. Verify the first event.** Setup and System health report receipts. Check the actual agents on each supported platform before release.
- [ ] **B10. Test an isolated installation.** The isolated ARM64 test queued four events from synthetic Claude Code and Codex hooks. Each event arrived once after reconnection. The administrator exported both sessions and downloaded the inventory. Verify interactive charts on both platforms. Document optional requests to GitHub, SMTP, webhooks and update servers.

### Security and data handling

- [x] **B11. Generate unique secrets.** New installations generate a random password and support mounted secret files. Use a restricted runtime database role. Test database TLS with certificate validation for external PostgreSQL.
- [x] **B12. Protect login and sessions.** Require HTTPS for team deployments. Verify secure cookies and trusted proxy settings. Rate-limit login requests. Keep login links out of team logs. Test recovery without working SMTP.
- [ ] **B13. Bound ingestion work.** The server limits request size, ingestion traffic and pending writes. Exercise the full exporter retry matrix before release.
- [x] **B14. Document access boundaries.** Leads currently see all teams. Test admin, lead and member access across pages, exports, device names and direct session links. Explain which token types establish person and team identity.
- [x] **B15. Make retention explicit.** Setup accepts a raw data limit. See [personal data](person-data.md) for export, deletion and the data that survives in backups.
- [x] **B16. Define delivery guarantees.** See [delivery guarantees](delivery-guarantees.md) for acknowledgements, replay and the risk of lost events.
- [x] **B17. Test credential rotation.** Preserve queued events when the token or destination changes. Report which events need the original credentials. Never resend old events to another organization automatically.

See [Docker port publishing](https://docs.docker.com/engine/network/port-publishing/), [Compose secrets](https://docs.docker.com/compose/how-tos/use-secrets/) and [OpenTelemetry security guidance](https://opentelemetry.io/docs/security/config-best-practices/).

## C. Before recommending production use

- [x] **C1. Add liveness and readiness endpoints.** Keep the existing /health redirect for people. Check the process separately from database connectivity, schema readiness and initialization. Add an app health check to Compose. Return no private data.
- [x] **C2. Add server diagnostics to the release.** Use the [release commands](diagnostics.md) to check readiness, configuration, job history and support data.
- [ ] **C3. Verify recovery off site.** The encrypted copy and local recovery tests passed. Repeat the restore from the real external destination. Verify login and webhook delivery separately.
- [ ] **C4. Test upgrades and recovery.** The [rehearsal](recovery-rehearsal.md) checked two source builds. Repeat with a published bundle and an older CLI.
- [x] **C5. Expose maintenance tasks.** The release includes retention, backfill, synchronization and recovery commands. Check completed attempts in System health.
- [x] **C6. Publish capacity measurements.** See the [capacity report](capacity.md) for results from 5 to 500 people with one reader. Measure concurrent use separately.
- [ ] **C7. Automate the release test.** CI tests a checkout and the release workflow tests both architectures. Verify the public download path after publication.

### Proposed operating schedule

| When | Operator check | Expected result |
|---|---|---|
| Continuously | Watch readiness, error rates, buffer pressure, disk capacity and job lag. | Alerts identify the failing service. Quiet teams do not trigger outage alerts by themselves. |
| Daily | Check backup age, retention runs, PostgreSQL growth and failed integrations. | The latest backup meets the agreed recovery point. Failed jobs have a reason and a retry procedure. |
| Weekly | Review inactive clients, rejected events, database maintenance and pending security updates. | Each exception has an owner. PostgreSQL autovacuum keeps up with deletes. |
| Monthly and before major upgrades | Restore to a separate host and time the process. Review privileged accounts and active tokens. | Recovery meets the agreed time limit. Disabled users cannot log in or send new events. |
| Each release | Publish change notes, supported CLI versions, image digests and migration instructions. | An operator can upgrade or recover without repository access. |

See [PostgreSQL backup methods](https://www.postgresql.org/docs/current/backup.html) and [GitLab restore prerequisites](https://docs.gitlab.com/administration/backup_restore/restore_gitlab/).

## D. After the first supported release

- [ ] **D1. Automate supply-chain checks.** The workflow scans dependencies and images. Verify the signed image and software bill of materials with the [release procedure](supply-chain.md) after publication.
- [ ] **D2. Add an administrative audit log.** The admin log covers roles, admin token actions, settings and integrations. Review coverage for personal tokens and exports.
- [ ] **D3. Publish a restricted-network installation guide.** The [network guide](quickstart.md#network-access) lists connections. Verify isolated updates and internal certificate trust in the target network.
- [ ] **D4. Test multiple replicas before supporting them.** Verify shared secrets, migration coordination, single execution of scheduled jobs and live updates across nodes.

## Product comparisons

| Reference | Practice to adopt |
|---|---|
| [Plausible Community Edition](https://github.com/plausible/community-edition) | Publish a versioned Compose setup with a clear public URL and persistent secret. |
| [Langfuse](https://langfuse.com/self-hosting/administration/headless-initialization) | Support repeatable initial setup without a browser. Create missing resources once. |
| [GitLab](https://docs.gitlab.com/administration/monitoring/health_check/) | Separate liveness and readiness. Provide tested restore instructions for the matching release and secrets. |
| [ClickHouse](https://clickhouse.com/docs/install/docker) | Restrict anonymous access to local use. [Test restores](https://clickhouse.com/docs/operations/backup) with real workloads. |
| [PostHog](https://posthog.com/docs/self-host) | Make support limits explicit. Geared should publish versioned releases if teams depend on self-hosting. |
