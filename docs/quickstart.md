# Start a private Geared installation

For a public release, use the [single Compose file](releases.md#try-a-public-release-locally). To build from source, use Docker Compose v2.23 or later in the checkout. Allow time for the first build. Keep the default loopback address for this trial.

1. Run `docker compose up -d --build --wait` in the checkout.
2. Run `docker compose exec -T geared bin/geared-server doctor --json`. Check that `ready` is true.
3. Run `docker compose exec geared bin/setup`. Open the private link within 15 minutes.
4. Create the administrator account. Set the time zone and raw data limit. An empty limit keeps all data.
5. Open **Setup**. To preview reports, select [**Explore demo**](demo.md). Select **Exit demo** to return.
6. Create a personal token. Use the displayed address for your server.
7. Install the client with `brew install geared-team/tap/geared-cli`. Follow the instructions under Setup for secure token input.
8. Restart the agents. Run `geared doctor` and start a session.
9. Check Setup for the receipt. Check `geared status` on the device for pending events.

Run `docker compose down` to stop the trial. Keep the volumes for the next start.

## Before you invite the team

Configure [HTTPS](installation.md#https-with-caddy), [email](installation.md#login-emails), [backups](offsite-backups.md) and [monitoring](monitoring.md). Review [access](access.md), [data removal](person-data.md) and [capacity](capacity.md). Run one application replica.

## Network access

- For local builds, allow the Docker registries and the package sources in the Dockerfile and lockfiles. Stage the images before you isolate a host.
- The public CLI uses Homebrew and GitHub for installation or updates. For restricted devices, copy a verified binary for the target platform. Specify the server during installation.
- Agents send telemetry to the configured ingestion address. They also need their own provider connections. Use the application address for downloads.
- Caddy needs DNS and certificate authority access for public certificates. For internal certificates, install the trusted root on every client and proxy.
- Configure outbound access for the selected SMTP server, GitHub API and Slack webhooks only when you enable those integrations.
- Allow the backup destination and monitoring traffic separately. Test the actual network policy before you enable production ingestion.
