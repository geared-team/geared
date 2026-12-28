# Changelog

## Unreleased

- Community administrators can download the server and client inventories and license notices under Settings > Instance > About.
- The Helm chart mounts separate temporary volumes for migrations and the server. Both containers use read-only root filesystems.

- Administrators can set raw data retention during setup and review maintenance results in System health.
- Operators can export or delete telemetry for one email address. Review the maintenance requirements in docs/person-data.md.
- Set GEARED_METRICS_TOKEN to enable Prometheus metrics. See docs/monitoring.md.

- The bundled PostgreSQL server requires TLS. Keep `postgres-tls.sh` with the Compose file for automatic certificate renewal.
- Login operations have separate limits per address. Clients behind a proxy share a quota unless you configure trusted proxy addresses.
- The bundled database now uses a separate migration service. Use `migrate` for restores. The upgrade replaces the original default administrator password.
- A migration adds an empty table for session ownership checks. Future retention runs keep an email digest or a conflict marker when they delete raw data.
- Member views and exports exclude sessions with conflicting ownership. The system page shows database TLS and role checks.

- The source checkout builds a local image without bundled client binaries.
- The release workflow builds Linux images for AMD64 and ARM64. Each Compose bundle selects the image by its SHA-256 digest.
- Setup requires a CLI that reads tokens from standard input. The target is Geared CLI 0.6.2+eea4c76b17cf. Version 0.5.0 lacks this option.
- The server applies database migrations at startup. Back up the stopped database, password and server key together before an upgrade.
- Restore the previous backup and its matching release files for rollback. The server does not reverse migrations.
