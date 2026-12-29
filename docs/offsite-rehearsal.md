# Encrypted backup recovery on 29 December 2026

Geared v0.2.0 recovered all 3 events in the encrypted backup. The source accepted 1 more event after the backup. Recovery lost only that event.

[Issue #5](https://github.com/geared-team/geared/issues/5) and the operator guides give no numerical recovery objectives. Both results met the provisional limits for this exercise. The 24-hour limit assumes the [daily backup schedule](offsite-backups.md). The 15-minute limit applies only to this small local test.

| Measure | Provisional limit | Observed result |
| --- | ---: | ---: |
| Recovery time objective (RTO), the maximum downtime | 15 minutes | 9.044 seconds through the final readiness check |
| Recovery point objective (RPO), the maximum age of recovered data | 24 hours | 2.359 seconds from the last recovered event to the outage |

The timer started immediately before the command to stop the source at 13:19:45.200 UTC. The last recovered event had a timestamp of 13:19:42.841 UTC. The lost event had a timestamp of 13:19:44.202 UTC. The backup finished 1.254 seconds before the outage.

| Step | Seconds since outage |
| --- | ---: |
| Both source containers stopped and the test service disconnected from the source network | 0.406 |
| The recovery host received the encrypted file | 0.570 |
| The verification script counted 78 migrations after a temporary restore | 2.777 |
| The new application and database containers started | 4.748 |
| The restore into the empty database finished | 5.338 |
| The data comparison passed and the server returned `ok` from `/readyz` | 7.115 |
| The administrator login checks passed | 7.729 |
| The local webhook received the digest and Geared reported success | 8.507 |
| A new event arrived and `/readyz` returned `ok` again | 9.044 |

## Test environment

The test used Docker 24.0.6 on Linux ARM64, PostgreSQL 17.12 and age 1.2.1. Both servers used the [published v0.2.0 image](published-upgrade.md). The backup scripts at commit `f59b7dcdd180b088a86bcf5c58e97a623689ac85` matched those at tag `v0.2.0`.

- The source and recovery servers each had a separate internal Docker network, PostgreSQL container, database volume and application filesystem. No container published a port.
- A storage container used `--network none`. Its dedicated volume also mounted at `/mnt/vault` on the source. The recovery server had no storage or source mounts.
- A recovery tools container ran the verification script and a local HTTPS test service. It left the default network before key generation. It joined only one internal network at a time.
- The test service used the network alias `hooks.slack.com` and a temporary certificate authority. Only the local service received requests. All accounts, tokens, keys and events were synthetic.

## Commands and checks

These excerpts use container names in `SRC`, `VAULT`, `TOOLS` and `REC`. The source and recovery containers used the same image and separate random database passwords. The scripts ran as `nobody`. The tools container had the PostgreSQL 17 server binaries on its search path.

```sh
IMAGE=ghcr.io/geared-team/geared@sha256:6d3670115d072d406524e0f44b43b650f39f3f92e054b72030fb7377f959f7f7
docker exec "$SRC" bin/migrate
docker exec -d "$SRC" bin/server
```

The source used `Geared.Accounts.create_first_admin/1` and `create_ingest_token/2` for one administrator and one personal token. The test set the instance name to `Offsite lab` and the time zone to `America/Sao_Paulo` in `instance_settings`. It used `Geared.Notify.save_setting/1` to save a USD 123.45 budget and the test webhook.

The administrator signed in through a recovery link. Three authenticated Claude Code `Stop` requests to `/v1/hooks` returned HTTP 200 for sessions `drill-1`, `drill-2` and `drill-3`. The test saved the comparison data before backup.

### Encrypt and publish

The tools container kept the private age identity. Only the public recipients file went to the source. The source had the age executable and the backup script in `/tmp`.

```sh
docker exec -u nobody "$TOOLS" sh -ec '
  umask 077
  mkdir /tmp/secure
  cd /tmp/secure
  age-keygen -o key
  age-keygen -y key >recipients
  chmod 644 recipients'
docker cp "$TOOLS:/tmp/secure/recipients" ./recipients
docker cp ./recipients "$SRC:/tmp/recipients"
docker exec "$SRC" sh -ec '
  export PATH=/tmp:$PATH GEARED_BACKUP_METRICS_FILE=/tmp/offsite.prom
  mountpoint -q /mnt/vault
  flock -n /tmp/offsite-backup.sh /tmp/offsite-backup.sh /mnt/vault/geared /tmp/recipients /app'
docker exec "$VAULT" sh -ec 'cd /mnt/vault/geared && ls -la && sha256sum *.age'
```

The job took 0.509 seconds. The vault contained only `geared-20261229T131943Z-1997ef2b58f6b322.tar.gz.age` with 28,607 bytes, mode 0600 and header `age-encryption.org/v1`. The source reported `geared_offsite_backup_timestamp_seconds 1798550383`.

### Recover without the source

The fourth hook, `drill-lost`, returned HTTP 200. PostgreSQL showed all 4 events before shutdown. The test stopped the disposable source and its database before retrieval.

```sh
set -eo pipefail
docker kill "$SRC" "$SRC_DB"
docker network disconnect "$SRC_NETWORK" "$TOOLS"
docker exec "$VAULT" sh -ec 'cat /mnt/vault/geared/*.age' |
  docker exec -iu nobody "$TOOLS" sh -ec 'umask 077; cat >/tmp/secure/copy.age; sha256sum /tmp/secure/copy.age'
docker exec -u nobody -e PATH=/usr/lib/postgresql/17/bin:/usr/local/bin:/usr/bin:/bin \
  -e GEARED_RESTORE_METRICS_FILE=/tmp/restore.prom "$TOOLS" \
  /tmp/verify-offsite-backup.sh /tmp/secure/copy.age /tmp/secure/key /app
```

Both encrypted files had SHA-256 `0ae43cdf76d8889e05935a51281b6418ecd318ef57f29e694a54c3da4e0a1c06`. The verifier reported `geared_restore_test_timestamp_seconds 1798550387`. A separate check removed the final byte from a copy with `truncate -s -1`. The verifier rejected that copy during authentication and wrote no success metric.

The verifier removes its temporary database. The test then created a new internal network, an empty PostgreSQL database and a fresh Geared container. It decrypted the entire archive before the second restore.

```sh
docker exec -u nobody "$TOOLS" age -d -i /tmp/secure/key -o /tmp/secure/archive /tmp/secure/copy.age
docker exec -u nobody "$TOOLS" cat /tmp/secure/archive |
  docker exec -i "$REC" bin/geared-server restore -
```

Before startup, the test ran the following queries with `psql -XAt -v ON_ERROR_STOP=1`. It compared the output with the source using `cmp`.

```sql
SELECT row_to_json(e) FROM public.events e ORDER BY id;
SELECT session_id FROM public.session_facts ORDER BY session_id;
SELECT row_to_json(i) FROM instance_settings i;
SELECT team, budget_usd, slack_webhook FROM notify_settings;
SELECT id, email, role FROM users ORDER BY id;
SELECT count(*) FROM schema_migrations;
```

Both outputs had SHA-256 `196a8e898067fbe8a1985de82ac46c71cf406c066681bdfac80edd7b296682da`. All 3 event rows, 3 session IDs, settings, encrypted webhook, administrator details and the migration count matched. A separate comparison of `sha256sum /var/lib/geared/secret_key_base` also passed.

### Check access and delivery

```sh
docker exec -d "$REC" bin/server
docker exec "$REC" curl -fsS http://localhost:4000/readyz
docker exec "$REC" bin/geared-server admin recover
```

Anonymous access to `/admin` returned HTTP 302. The original session cookie returned HTTP 200. A fresh login used the recovery link, the form cookie and the hidden request verification token. The test posted `user[token]` and `_csrf_token` to `/users/log-in`. The new cookie also returned HTTP 200 for `/admin`.

The test loaded the local certificate authority on each running server. It used the stored webhook without entering the URL again.

```sh
docker exec "$REC" bin/geared rpc '
  :ok = :public_key.cacerts_load(~c"/tmp/ca.crt")
  {_, :sent} = Geared.Notify.send_test_digest(nil)'
```

The stub checked the POST path `/services/offsite-test` and the JSON text field. It received a 1,177-byte weekly digest from the recovery server and returned HTTP 200 with `ok`. The original ingestion token then added `drill-new` with HTTP 200. The recovered database contained 4 events and 4 sessions. It did not contain `drill-lost`.

## Limits and cleanup

All containers shared one Docker engine. The vault simulated external storage with a separate volume. The exercise did not test a remote provider, site loss, retention, cron execution or network transfer speeds. It used the local release mode of the scripts and a bundled application key.

The timer included retrieval, both restores and application checks. It excluded image downloads, preparation of the recovery tools, incident detection and traffic changes. A small backup taken seconds before shutdown cannot establish daily coverage or recovery time at production scale. The test used HTTP login and a local webhook. It did not test browsers, email, external identity providers or Slack.

The test removed all 6 containers, both networks, both database volumes, the vault volume and the temporary directory. Docker listed no matching resources after cleanup.
