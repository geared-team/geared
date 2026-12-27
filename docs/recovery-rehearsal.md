# Recovery rehearsal on 27 December 2026

The test used Linux ARM64 containers, Docker 24.0.6, Compose 2.23.0 and PostgreSQL 17.12. It compared local builds of `origin/main` at `9624f5e` and the working tree based on `a2278de`. Separate Compose projects used synthetic data and local ports.

## Results

The old server accepted 3 hooks for 2 users. The test set historical dates and added 3 request events directly in PostgreSQL. The table shows raw event totals before any new writes.

| Installation | Applied migrations | Users | Sessions | Events | Reported cost |
| --- | ---: | ---: | ---: | ---: | ---: |
| Original | 71 | 2 | 3 | 6 | USD 4.50 |
| Upgrade on existing volumes | 73 | 2 | 3 | 6 | USD 4.50 |
| Archive restore into an empty database | 73 | 2 | 3 | 6 | USD 4.50 |
| Rollback from stopped volumes | 71 | 2 | 3 | 6 | USD 4.50 |

The application key matched the original at each step. The revoked token returned HTTP 401 each time. The replacement token returned HTTP 200 on the original server. The restored server accepted a new hook from the second user.

- A clean install passed `/healthz` and `/readyz`. The server used TLS 1.3 and a database role without superuser privileges.
- The online backup passed verification. The [restore command](operations.md#restore-a-backup) used the `migrate` service. A second restore rejected the populated database.
- After a refresh, the restored daily summaries showed USD 1.25 for 18 December and USD 3.25 for 23 December.
- A second upgrade replaced the legacy database password. PostgreSQL rejected the old password from the application container. A restart with an empty runtime password volume generated a different password and kept all 7 events.
- The database health check replaced a certificate with 15 days left and verified the new certificate after reload.

## Rollback and deletion

Stop writes before the [upgrade](releases.md#upgrade). Save the stopped `db`, `db_password` and `data` volumes together. For rollback, restore all three into empty volumes with their original ownership. Start the matching old build. The old image alone cannot undo schema changes.

The [person commands](person-data.md) rejected an incorrect confirmation. Confirmed deletion removed 4 events and their session summaries. Both accounts and the other person's 2 events remained. Both copies contained the original 6 events. Repeat deletions before you reconnect a restored server.

The first image wrote a missing library warning before the JSON output. A fresh build with `libsctp1` repeated the upgrade. The exported JSON parsed without filtering and contained all 4 selected events. The preview showed zero rows after deletion.

The test did not cover published images, an older client, browser login, external integrations or offsite storage.
