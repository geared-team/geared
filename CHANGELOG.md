# Changelog

## v0.1.0

Geared Community is a self-hosted dashboard for teams that use AI coding agents. It links sessions to GitHub pull requests and tracks token costs, developer time and agent time.

### Installation

- Use Docker Compose to run Geared and PostgreSQL on Linux AMD64 or ARM64. The release bundle pins the server image by digest.
- Run `docker compose exec geared bin/setup` to create the first administrator. Open the private link within 15 minutes.
- Connect a developer laptop from Setup. The release includes Geared CLI `0.6.2+eea4c76b17cf`, which reads tokens from standard input. Source builds omit the CLI by default.
- Configure HTTPS and email before inviting your team. See the [installation guide](https://github.com/geared-team/geared/blob/v0.1.0/docs/quickstart.md).

### Operations and privacy

- Set the retention period for raw data during setup. Review maintenance results, database roles and TLS status in System health.
- Members cannot view or export sessions with conflicting ownership. Retention keeps an email digest or a conflict marker after it deletes raw data.
- Operators can export or delete telemetry for one email address. See the [personal data guide](https://github.com/geared-team/geared/blob/v0.1.0/docs/person-data.md).
- Login operations have separate limits per address. Configure trusted proxy addresses if a reverse proxy serves multiple clients.
- Set `GEARED_METRICS_TOKEN` to enable Prometheus metrics. Administrators can download software inventories and license notices from Settings > Instance > About.

### Upgrading from an earlier checkout

- Stop the services and back up the `db`, `db_password` and `data` volumes together. To roll back, restore the backup with its matching release files. Geared does not reverse migrations.
- Compose runs migrations in the `migrate` service. Use that service for restores. The bundled database replaces the original default administrator password on upgrade.
- The bundled PostgreSQL server requires TLS. The release Compose file includes the certificate renewal script. Source builds need `postgres-tls.sh` beside the Compose file.
- The Helm chart uses separate temporary volumes for migrations and the server. Both containers use read-only root filesystems.
