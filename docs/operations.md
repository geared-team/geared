# Operate a Geared server

For a new server, start with the [installation guide](releases.md). Use the [historical import guide](historical-import.md) to load existing OpenTelemetry requests.

## Check the installation

Run these commands in the Compose project directory. On another platform, run the same executable in the application container.

```sh
docker compose exec geared bin/geared-server doctor
docker compose exec geared bin/geared-server upgrade check
```

The upgrade check compares the installed migrations with the running release. It does not apply migrations. Set `GEARED_AVAILABLE_VERSION` to compare the running version with an approved version. Geared does not contact an update server.

Open **Settings > System health** for the latest receipts, pending rollups, database size, disk space and backup time. Use **Data health** for individual machines. A receipt time shows when the server received data. It cannot show events still on a laptop. Run `geared status` on the laptop to check its local queue.

The database TLS row shows the app setting and the protocol that PostgreSQL reports for the current connection. A proxy can use different settings on each connection. The role row checks superuser status and permission to create objects in the public schema. These checks do not list all grants.

The SMTP indicator shows the configuration state. The scheduled GitHub indicator resets on restart. The maintenance history keeps completed results across restarts. See [monitoring](monitoring.md) for metrics and disk estimates. The TLS indicator reads the validity dates of a public certificate from `GEARED_TLS_CERT_FILE`. Mount only the public certificate, without its private key. Check certificates on Fly or Caddy separately if the file is unavailable. A date check cannot verify the certificate that a remote client receives.

## Connect a cost report

Only Geared admins can connect a provider or open **Enterprise spend**. Each connection is optional. Use a separate read-only key for each provider and organization. You do not need to enter prices or invoice amounts.

1. Open **Settings > Integrations > Enterprise spend**.
2. Create a key for the account that your team uses.
   - For [Claude Enterprise](https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api), grant only `read:analytics`. The beta report must be available to your organization.
   - For [ChatGPT Enterprise](https://learn.chatgpt.com/docs/enterprise/analytics-api?site_locale=en), enable Daily Usage Analytics. Create a workspace Admin key with only `enterprise.analytics.usage.read`. Enter the ChatGPT workspace ID in Geared. The older Codex analytics permission alone does not grant access.
3. Paste the key into the field for that provider.
4. Select **Save key**.
5. Open **Token cost > Enterprise spend**. Select a month to check access.

Use enterprise credentials. Keys for the OpenAI Platform and Claude Console are outside the scope of these instructions.

Geared encrypts the credentials in the organization database. It sends read requests over HTTPS when you open the report or change the month. ChatGPT returns daily records for individual users. Geared sums usage and discards the records. It does not save the reports.

## Read the enterprise report

| Source | What the number covers | Unit |
| --- | --- | --- |
| Claude Enterprise | Claude Code usage across the organization after discounts and before credits | USD |
| ChatGPT Enterprise | All workspace products, including ChatGPT and Codex | USD or credits, as reported by OpenAI |
| Token cost | The estimated value of tokens in tracked sessions | USD |

Geared keeps credits separate from dollars. It does not assign the full ChatGPT total to Codex. The provider reports can include work outside Geared. They cover complete UTC days only. Recent usage can arrive late. A missing report does not mean zero usage. Team and agent filters do not apply.

For example, a workspace can report 800 credits while Geared estimates USD 120 for tracked sessions. The 800 credits cover the workspace. The USD 120 estimate does not tell you how much you paid. Check the invoice for seat fees, credits and taxes.

Geared uses **Token cost** for budgets, forecasts and cost per merge. Connecting a provider does not change those metrics.

To disconnect a provider, select **Remove settings** on its integration card. Revoke the key at the provider.

## Limit login requests

Each server allows 30 attempts per minute per address for each login operation. Each email address can receive up to three login links in five minutes. A restart clears the counters.

By default, clients behind a proxy share its quota. List only fixed proxy IP addresses in `GEARED_TRUSTED_PROXIES`. Separate addresses with commas. Each trusted proxy must replace `X-Forwarded-For` or append the address of its peer. Geared reads that list from the right and stops at the first untrusted address. Leave the setting empty if proxy addresses can change owners.

## Recover access

Run these commands on the server in the Compose directory. You do not need SMTP.

If the server has one administrator, generate a private login link without an email address.

```sh
docker compose exec geared bin/geared-server admin recover
```

If the server has multiple administrators, the command stops without issuing a link. List the administrator addresses.

```sh
docker compose exec geared bin/geared-server admin list
```

Replace the example address with yours.

```sh
docker compose exec geared bin/geared-server admin recover admin@example.com
```

Open the private link within 15 minutes. Each link works once. A new link cancels the previous recovery link for that administrator. The audit log records each issued link.

Recovery cannot create an account or promote a member. On a new server without users, run `docker compose exec geared bin/setup` to create the first administrator.

## Back up the installation

Run the backup while the server is online. The release includes PostgreSQL 17 client tools. Use a matching client for a newer external database.

```sh
docker compose exec geared bin/geared-server backup
docker compose exec geared bin/geared-server backup list
```

The default directory is `/var/lib/geared/backups`. Use `GEARED_BACKUP_DIR` to select another writable volume. Allow space for the dump and archive. Each archive contains a PostgreSQL dump, a checksum manifest and the local application key when Geared manages it.

**The local archive is not encrypted.** Restrict access and encrypt each copy before you store it off the server. Keep an external `SECRET_KEY_BASE` in a separate secret store. The archive records its fingerprint. Save your Compose files, environment settings, mounted secrets and proxy configuration separately.

Copy a completed archive to protected storage. Replace the example filename with a name from the backup list.

```sh
umask 077
docker compose cp geared:/var/lib/geared/backups/geared-EXAMPLE.tar.gz ./geared-EXAMPLE.tar.gz
```

Use the [encrypted backup job](offsite-backups.md) to schedule copies outside the application. Check the last successful copy daily. Repeat the restore test before upgrades. A local file date alone does not prove recovery works.

## Restore a backup

Use only a trusted archive. [PostgreSQL explains the risks of restoring a dump](https://www.postgresql.org/docs/17/app-pgrestore.html). Checksums detect damage. They do not identify the sender.

Use a separate host or an isolated Compose project. Use an empty database and a fresh data volume. Block outbound webhooks and email during verification. Use the same release that made the backup. Unset both `GEARED_DATABASE_URL` and `GEARED_MIGRATION_DATABASE_URL` before a local restore. Supply the original external application key if the source used one.

The following commands assume the default Compose database. Use a new project name. Set `ARCHIVE` to the absolute path of the archive.

```sh
export COMPOSE_PROJECT_NAME=geared-recovery
export ARCHIVE="$PWD/geared-EXAMPLE.tar.gz"
docker compose up -d --wait db
docker compose run --rm --no-deps -T migrate bin/geared-server restore - < "$ARCHIVE"
docker compose exec db psql -U geared -c 'SELECT count(*) FROM users'
docker compose exec db psql -U geared -c 'SELECT count(*) FROM events'
```

Compare the counts with the source. The restore rejects an occupied public schema and a different application key. It loads the database in one transaction. It does not replace the production database.

Start the restored server only after you isolate its network and check its settings. Verify login, integration settings, historical totals and a synthetic event. Follow [the release guide](releases.md) to upgrade or roll back.

## Bundled PostgreSQL TLS

Source builds use `ops/postgres/postgres-tls.sh`. The release file includes the script. The database runs this script as root. Restrict write access to the deployment directory.

Compose creates a private certificate authority (CA) on first use. PostgreSQL rejects unencrypted TCP connections. The app, migrations, backups and restores verify the CA and the name `db`. Local PostgreSQL administration can still use a Unix socket.

The database checks the certificates at startup and daily through its Docker health check. Keep health checks enabled.

- The server certificate lasts 90 days. The script replaces it and its key with 30 days left.
- The CA certificate lasts 3,650 days. The script renews it with the existing CA key when 365 days remain.
- PostgreSQL reloads the certificate for new connections. Existing connections stay open. The health check compares the certificate in use with the new file.

The `db_ca` volume stores the CA key. The `db_tls` volume stores the server key and certificate. The app and migration service mount only the public CA certificate directory, `db_trust`, read-only.

For a fresh restore, let Compose create all three TLS volumes. If a private key leaks, stop the installation and investigate the exposure. Replace all three TLS volumes together on a trusted host. Keep the database, passwords and application data. Never use `docker compose down -v` on the installation. Restart the services and check **Settings > System health**. Replace any other exposed credentials.

## Storage encryption

TLS protects connections. Use encrypted storage for Docker volumes, temporary backup files and snapshots. On Linux, use an encrypted block device such as LUKS or provider-managed disk encryption. Check the actual volume location and the provider's snapshot settings. Keep recovery keys separately. Disk encryption cannot prevent reads by users with access to the mounted data.

The local backup command creates an unencrypted archive. Use the [encrypted backup job](offsite-backups.md) for off-site copies.

## Connect to external PostgreSQL

Use `DATABASE_URL` in the server environment. The Compose file maps `GEARED_DATABASE_URL` to this setting. The default Compose project still starts the bundled database.

Set `GEARED_DATABASE_TLS=verify-full` for a remote database. Use the database hostname from its certificate. Remove SSL parameters from the URL when you use this setting. Geared also accepts `sslmode=verify-full` alone. It upgrades `require` and `verify-ca` to full hostname verification. Use `GEARED_DATABASE_CA` for a mounted CA certificate file when the issuer is private. See [PostgreSQL certificate verification](https://www.postgresql.org/docs/17/libpq-ssl.html).

## Control ingestion

Production requires a token before JSON parsing. The default quota is 6,000 requests per token per minute on each server. Agents that share a token share its quota. Set `GEARED_INGEST_REQUESTS_PER_MINUTE` to change the quota. HTTP 429 includes a retry delay in seconds. The body limit is 64,000,000 bytes before and after gzip decompression. Apply network limits for unauthenticated traffic at your proxy.

Read [delivery guarantees](delivery-guarantees.md) before changing client retry settings. Preserve local queues during token rotation. A queue associated with old credentials can require those credentials to resume delivery.

## Inspect the instance

In Community, sign in as an administrator and open **Settings > Instance**.

- **Overview** shows the running version, database size and free space on the application volume. External PostgreSQL can use a different disk. The device count covers reported CLI installations, including inactive clients.
- **Storage** groups tables and indexes by purpose. The retention job records a daily sample. The 30-day projection requires at least 24 hours of history. Deleting rows can free space inside PostgreSQL without reducing the database file size.
- **Backups** shows the latest 30 nonempty archives and warns when the newest local copy is at least 24 hours old. Check the separate off-site date if your backup job uses temporary local storage.
- **Updates** contacts GitHub only when you select **Check for updates**. Set `GEARED_AVAILABLE_VERSION` to a specific version for offline checks. See the [release procedure](releases.md) before changing versions.
- **Network** shows configured application connections. The page does not inspect traffic from other containers or agent devices. See the [network requirements](quickstart.md#network-access).

The backup command records its duration next to the archive. The verification command records the time after it checks a local archive in the backup directory. Keep the `.duration` and `.verified` files with the corresponding archive. Remove them when you remove the archive. These files provide history only. Verify the archive again before a restore.

### Report recovery tests

Set `GEARED_BACKUP_METRICS_FILE` on the backup host to write `offsite.prom`. Set `GEARED_RESTORE_METRICS_FILE` on the recovery host to write `restore.prom`. The scripts update each report only after success.

Copy only the two timestamp files to a dedicated directory on the application host. Mount the directory read-only on the Geared container. Set `GEARED_BACKUP_REPORT_DIR` to the path inside the container. The default is the backup directory. Keep the recovery key and backup storage separate from the application host.

## Suggested operating schedule

| When | Operator check | Expected result |
|---|---|---|
| Continuously | Watch readiness, error rates, buffer pressure, disk capacity and job lag. | Alerts identify the failing service. Quiet teams do not trigger outage alerts by themselves. |
| Daily | Check backup age, retention runs, PostgreSQL growth and failed integrations. | The latest backup meets the agreed recovery point. Failed jobs have a reason and a retry procedure. |
| Weekly | Review inactive clients, rejected events, database maintenance and pending security updates. | Each exception has an owner. PostgreSQL autovacuum keeps up with deletes. |
| Monthly and before major upgrades | Restore to a separate host and time the process. Review privileged accounts and active tokens. | Recovery meets the agreed time limit. Disabled users cannot log in or send new events. |
| Each release | Publish change notes, supported CLI versions, image digests and migration instructions. | An operator can upgrade or recover without repository access. |

See [PostgreSQL backup methods](https://www.postgresql.org/docs/current/backup.html) and [GitLab restore prerequisites](https://docs.gitlab.com/administration/backup_restore/restore_gitlab/).
