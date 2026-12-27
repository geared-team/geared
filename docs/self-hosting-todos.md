# Geared self-hosting checklist

Review date: 2026-12-26. See the README for current installation and maintenance commands.

Start with one organization per installation, one Geared instance and PostgreSQL. Support one HTTPS address first. Let operators use a separate address for ingestion.

## Verification record

See [operations](operations.md), [delivery guarantees](delivery-guarantees.md) and [release checks](releases.md). The source build and restore test use disposable PostgreSQL databases. Publication still requires repository protection settings and a review of the public history.

## What works today

- Compose binds the app to loopback by default. PostgreSQL has no published host port. The app container runs as an unprivileged user.
- Setup uses `GEARED_INGEST_URL` when set. Otherwise, it uses saved addresses or the request address. The CLI accepts an explicit `--server`.
- Geared supports person, team and organization tokens. Revoking all tokens keeps anonymous ingestion disabled once the first token exists.
- Retention, rollups, notification delivery and GitHub synchronization already have background workers. Operators need status and recovery procedures for these jobs.
- The local CLI 0.6.0 build supports diagnostics, token input through stdin and retry previews. Check the published client before using these features in Setup.

## A. Before the server repository becomes public

- [ ] **A1. Choose the server license.** Add LICENSE and verify third-party licenses for code, fonts, icons and bundled binaries. Document how the server license relates to the Apache-2.0 CLI.
- [ ] **A2. Review the full public history.** Scan branches, tags, fixtures, screenshots, prototypes and workflow artifacts for credentials and private data. Revoke exposed credentials before publication. Review internal planning files separately.
- [x] **A3. Add SECURITY.md and CONTRIBUTING.md.** Give maintainers a private reporting channel. State which versions receive fixes and how users learn about security updates.
- [ ] **A4. Separate public tests from deployment.** Give pull requests read-only access and no production credentials. Restrict Fly and image publication to protected environments. Pin actions by commit and verify the Fly installer checksum.
- [x] **A5. Test the public checkout.** Build and test from a clean clone without private repositories, production credentials or a Geared Cloud account. Document the build without bundled clients.

See [GitHub licensing](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository) and [repository security](https://docs.github.com/en/code-security/getting-started/securing-your-repository).

## B. Before inviting a team to install Geared

### Distribution and setup

- [ ] **B1. Repair the public install path.** The README Compose URL and the public Docker Hub latest tag lookup both returned HTTP 404. The last [image build](https://github.com/geared-team/geared/actions/runs/46993932066) failed at registry login. Publish the Compose file and an organization-owned image for AMD64 and ARM64. Verify anonymous downloads.
- [ ] **B2. Pin each release.** Link a specific image, Compose file and compatible CLI release. Record digests and checksums. Test that rebuilding an older server release cannot silently select a newer CLI.
- [x] **B3. Separate local and team setup.** Only development and tests allow anonymous use before setup. In team mode, block dashboard access and ingestion until each has its own credentials. Test first boot, restart, removal of the last user and revocation of the last token.
- [x] **B4. Make first setup repeatable.** Create the first admin once. Replace reusable setup links in logs with an expiring, single-use code. Support unattended setup from mounted secrets. Restarting must not restore a revoked role or token.
- [ ] **B5. Document both network layouts.** Provide working HTTPS proxy examples with WebSocket support. Keep port 4000 private. Verify login links, the browser origin and agent URLs with a nonstandard port.
- [ ] **B6. Separate downloads from ingestion.** Serve /install.sh and /client/* on the app host. In a split deployment, expose only POST /v1/logs, /v1/metrics, /v1/hooks and /v1/hooks/batch on the ingest host. Test installation with all other paths blocked there.
- [ ] **B7. Keep telemetry on the selected server.** Validate the configured address at startup. Accept the same URL format as the CLI. Show the destination before installation. Preserve an existing custom server during reinstall unless the user explicitly changes it. Reject unreadable or invalid saved settings without sending events elsewhere.
- [ ] **B8. Remove tokens from generated commands.** Use protected token input or short-lived enrollment. Do not put a bearer token in process arguments, URLs, shell history or diagnostic output. Test manual setup, the bundled installer and managed deployment.
- [ ] **B9. Verify the first event.** Show the last accepted hook and the last OTLP log and metric separately by agent. Display the last receipt time and client build when available. An authentication check alone cannot prove delivery.
- [ ] **B10. Test an isolated installation.** Block outbound network access after staging the release. Send synthetic events from both agents. Confirm local charts work and no telemetry goes to Geared Cloud. Document optional requests to GitHub, SMTP, webhooks and update servers.

### Security and data handling

- [x] **B11. Generate unique secrets.** New installations generate a random password and support mounted secret files. Use a restricted runtime database role. Test database TLS with certificate validation for external PostgreSQL.
- [x] **B12. Protect login and sessions.** Require HTTPS for team deployments. Verify secure cookies and trusted proxy settings. Rate-limit login requests. Keep login links out of team logs. Test recovery without working SMTP.
- [ ] **B13. Bound ingestion work.** Authenticate before parsing large JSON bodies. Limit request size, decompressed size, concurrency and per-token traffic. Verify 401, 413, 429 and 503 handling with the CLI and OTLP exporters.
- [x] **B14. Document access boundaries.** Leads currently see all teams. Test admin, lead and member access across pages, exports, device names and direct session links. Explain which token types establish person and team identity.
- [ ] **B15. Make retention explicit.** Show the raw-data limit during setup. List records that survive pruning, including PR links and session facts. Verify deletion and export for one person across raw data, device summaries, rollups and backups.
- [ ] **B16. Define delivery guarantees.** The OTLP buffer can acknowledge data before PostgreSQL commits it. Test abrupt shutdown, database downtime and replay. Document the loss window and offer durable receipt before promising lossless delivery. Test the separate hook batch path independently.
- [x] **B17. Test credential rotation.** Preserve queued events when the token or destination changes. Report which events need the original credentials. Never resend old events to another organization automatically.

See [Docker port publishing](https://docs.docker.com/engine/network/port-publishing/), [Compose secrets](https://docs.docker.com/compose/how-tos/use-secrets/) and [OpenTelemetry security guidance](https://opentelemetry.io/docs/security/config-best-practices/).

## C. Before recommending production use

- [x] **C1. Add liveness and readiness endpoints.** Keep the existing /health redirect for people. Check the process separately from database connectivity, schema readiness and initialization. Add an app health check to Compose. Return no private data.
- [ ] **C2. Add server diagnostics to the release.** Report versions, migrations, active token count, last receipts, queue pressure, rollup lag and failed jobs. Run without Mix or source files. Redact secrets and personal identifiers.
- [ ] **C3. Verify recovery off site.** See the [encrypted backup job](offsite-backups.md). Back up PostgreSQL, configuration and the data volume or external secret key. Store encrypted copies off the host. Restore into an isolated instance with outbound notifications disabled. Verify login, webhook decryption, event counts and spend totals.
- [ ] **C4. Test upgrades and recovery.** Upgrade the previous release with populated volumes and an older CLI. Verify migration results and historical totals. Document when rollback requires restoring the database and matching keys.
- [ ] **C5. Expose maintenance tasks.** Give operators release commands for retention previews, rollup backfill, GitHub resync and administrator recovery. Show progress, prevent duplicate jobs and test restart after interruption.
- [ ] **C6. Publish capacity measurements.** Measure events per day, disk growth, peak memory, ingestion latency and dashboard latency with retention enabled. Record the hardware and workload. State the tested limit for one instance.
- [ ] **C7. Automate the release test.** Start from the public Compose URL on a clean host. Create the admin and token. Ingest data, revoke the token, restart, upgrade and restore. Fail publication if any check fails.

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

- [ ] **D1. Automate supply-chain checks.** Publish a software bill of materials, signed images and verification instructions. Scan dependencies and container images for known issues.
- [ ] **D2. Add an administrative audit log.** Record role changes, token creation and revocation, exports and retention changes. Exclude secret values.
- [ ] **D3. Publish a restricted-network installation guide.** Include offline client updates, internal certificate authorities and a complete list of optional outbound connections.
- [ ] **D4. Test multiple replicas before supporting them.** Verify shared secrets, migration coordination, single execution of scheduled jobs and live updates across nodes.

## Product comparisons

| Reference | Practice to adopt |
|---|---|
| [Plausible Community Edition](https://github.com/plausible/community-edition) | Publish a versioned Compose setup with a clear public URL and persistent secret. |
| [Langfuse](https://langfuse.com/self-hosting/administration/headless-initialization) | Support repeatable initial setup without a browser. Create missing resources once. |
| [GitLab](https://docs.gitlab.com/administration/monitoring/health_check/) | Separate liveness and readiness. Provide tested restore instructions for the matching release and secrets. |
| [ClickHouse](https://clickhouse.com/docs/install/docker) | Restrict anonymous access to local use. [Test restores](https://clickhouse.com/docs/operations/backup) with real workloads. |
| [PostHog](https://posthog.com/docs/self-host) | Make support limits explicit. Geared should publish versioned releases if teams depend on self-hosting. |
