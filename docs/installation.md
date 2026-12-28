# Install and configure Geared Community

## Run Geared

### With Docker Compose

For a public release, use the [single Compose file](releases.md#try-a-public-release-locally). The following steps build Geared from source.

Run Docker Compose v2.23 or later from the repository root. The local build needs no environment variables.

1. Run `docker compose up -d --build --wait`.
2. Run `docker compose exec geared bin/setup`.
3. Open the private link within 15 minutes. Create the first admin account.
4. Set the application URL and time zone. Set an ingestion URL only for a separate ingestion host.
5. Open Setup. Create a token and follow the instructions for your agent.

The default address is http://localhost:4000. Compose binds to loopback and keeps PostgreSQL on the internal network. The bundled PostgreSQL server requires TLS. Compose manages [certificates and renewal](operations.md#bundled-postgresql-tls). Use encrypted storage for Docker volumes.

Source builds omit the CLI by default. On macOS, run `brew install geared-team/tap/geared-cli`. Follow the instructions in Setup to connect the CLI to your server.

Compose uses `compose.override.yaml` to build the checkout. To use an existing image, run `GEARED_IMAGE=your-image:tag docker compose -f compose.yaml up -d --wait`. Use the same file and project name for subsequent commands.

### HTTPS with Caddy

Use this option on a server without a reverse proxy. Use Docker Compose v2.23 or later. The Caddy file removes the published application port. Only Caddy publishes TCP ports 80 and 443.

1. Point the application hostname at the server.
2. Allow inbound TCP connections on ports 80 and 443.
3. Add these lines to `.env` in the project directory. Replace the example hostname.

   ```dotenv
   COMPOSE_FILE=compose.yaml:compose.override.yaml:ops/caddy/compose.caddy.yaml
   PHX_HOST=geared.example.com
   ```

4. Run `docker compose up -d --build --wait`.
5. Check `https://geared.example.com/readyz` for the response `ok`.
6. For a new installation, run `docker compose exec geared bin/setup`.
7. Open the private link and connect the first agent.

Caddy obtains and renews certificates for public domains. Keep the `caddy_data` volume across upgrades. Protect its private keys. Check `docker compose logs caddy` if certificate issuance fails.

By default, agents use the application hostname. For a separate hostname, point a second DNS record at the server. Add `GEARED_INGEST_URL=https://ingest.example.com` to `.env` before startup. Use a different hostname without a path or port. Caddy accepts only POST requests to `/v1/logs`, `/v1/metrics`, `/v1/hooks` and `/v1/hooks/batch` on that hostname. Use the application hostname for sign-in and client downloads.

### HTTPS with an existing proxy

Omit `ops/caddy/compose.caddy.yaml` when Fly or another proxy manages TLS. Forward WebSocket connections. Set `PHX_HOST` to the public hostname. Set `PHX_URL_PORT` for a nonstandard public port. Use `GEARED_BIND` and `GEARED_PORT` to change the private listener. Keep the HTTP listener private. Geared sets secure cookies when the public address uses HTTPS.

### Configure the instance

- **Settings > Instance** controls the workspace name, public addresses and time zone.
- **Settings > Integrations** stores encrypted SMTP credentials and the GitHub token. Configure email before inviting people.
- **Settings > System health** shows versions, database size, active tokens and rollup progress.
- **Settings > Audit log** shows the last 50 recorded administrative changes.

In Community, open **Settings > Instance** for [storage, backups, updates and network settings](operations.md#inspect-the-instance). Use the checklist in **Setup** to verify the first connection.

Optional Community tools include [OpenID Connect](oidc.md), [team configuration](team-config.md), [historical imports](historical-import.md), the [analytics API](analytics-api.md) and [operational alerts](alerts.md). See the [Helm chart](../ops/helm/geared/README.md) for Kubernetes. Use one application replica. See the [two-node test results](replicas.md).

Environment values take priority over saved values. The corresponding fields show which settings the operator manages.

- `GEARED_INSTANCE_NAME`, `PHX_HOST`, `GEARED_INGEST_URL` and `GEARED_TIMEZONE` control the workspace settings.
- `GEARED_GITHUB_TOKEN` supplies GitHub access. Set `GEARED_GITHUB_SYNC=off` to disable hourly sync.
- `SMTP_HOST` selects the operator's mail settings. See "Login emails".
- For mounted secrets, pass the file path in the corresponding variable with the suffix `_FILE`. For example, use `SECRET_KEY_BASE_FILE`. Mount the file and pass its path to the container. A nonempty direct value takes priority.

### Operate and upgrade the server

Use `/healthz` for process checks and `/readyz` for database and migration checks. Run these commands on the running server.

```sh
docker compose exec geared bin/geared-server doctor
docker compose exec geared bin/geared-server upgrade check
docker compose exec geared bin/geared-server backup
docker compose exec geared bin/geared-server backup list
docker compose exec geared bin/geared-server retention preview
```

The preview shows the cutoff and retained event types. Review the policy before you run `retention run`. The command can delete raw data. Use `rollups backfill` for one backfill step and `github sync` for a manual sync.

Back up PostgreSQL and the `data` and `db_password` volumes together. Preserve any external `SECRET_KEY_BASE`. The application key protects cookies and saved credentials. Compose generates separate passwords for migrations and the running app. It replaces the original default database password during the upgrade. See [database roles](database-roles.md) and [encrypted backups](offsite-backups.md).

Run `docker compose down` to stop the installation. Keep the volumes. After an update, run `docker compose up -d --build --wait` again. The server runs migrations before startup.

## People, roles and login

Production requires a login and a valid ingestion token from the start. Local development allows anonymous access until the first account exists.

People log in with a magic link. A person enters their email on the login page, and Geared sends a link that works once, for 15 minutes. There is no registration: an admin invites each person by email.

### Add the first admin

Run `docker compose exec geared bin/setup` to get a private setup link. The link expires after 15 minutes. After the first account exists, the setup page returns HTTP 404.

For unattended setup, configure email and set `GEARED_ADMIN_EMAIL` before the first start. Geared creates the admin only if the database contains no users. Restarting the server cannot restore a revoked role. Assign another admin before you remove or demote the last admin.

### Roles

See the [access matrix](access.md) for each page, download and token type.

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
- **Production:** Configure SMTP under Settings > Integrations or set the variables below. Geared uses STARTTLS.
  - `SMTP_HOST`: the SMTP server, for example `smtp.example.com`.
  - `SMTP_PORT`: the port. The default is 587.
  - `SMTP_USERNAME` and `SMTP_PASSWORD`: the login for the SMTP server.
  - `GEARED_MAIL_FROM`: the sender, as an address (`login@example.com`) or a name and an address (`Geared <login@example.com>`). The default is `Geared <geared@localhost>`.

Without SMTP, production does not send login links or write emails to the log. An operator can [recover an existing administrator account](operations.md#recover-access).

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
