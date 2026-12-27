# Export or delete one person's telemetry

Use the exact email address from the telemetry, including its case. Check the address with the person first. A shared token can put the same address on data from several people. Geared cannot separate those people.

Schedule a maintenance window. Each command scans stored data and blocks writes to the affected tables until the transaction ends. The export must fit in server memory.

1. Pause incoming telemetry and wait for pending batches and background jobs to finish.
2. Stop the person's exporters and hooks before deletion.
3. Check for queued retries on the person's devices.
4. Keep the server running for the commands below.

## Preview and export

Run the preview. Check the email and the row count for each table.

```sh
docker compose exec -T geared bin/geared-server person preview one@example.org
```

To export the data, use a new file in a private directory. The JSON file contains the email and a list of rows for each table. Protect the file like a database backup. Check the command status before you use the file.

```sh
umask 077
docker compose exec -T geared bin/geared-server person export one@example.org > person.json
```

## Delete and verify

Deletion removes the selected rows in one transaction. Copy the value of `confirmation` from the reviewed preview in place of `TOKEN`. A change to the selected rows can invalidate the token. Run the preview again if the server rejects the token.

```sh
docker compose exec -T geared bin/geared-server person delete one@example.org --confirm TOKEN
docker compose exec -T geared bin/geared-server person preview one@example.org
```

Check that every count is zero before you resume traffic. A new upload can restore deleted data.

## Scope

Geared follows session links between main threads and subagents. It checks raw email attributes, session facts, retained ownership records, labels and rollups. It also checks the email and session identifiers in stored OpenTelemetry batches. The commands stop if a session has conflicting owners or a batch contains records outside the selection. Investigate the original source before you retry.

The selection includes the following data.

- Raw events and metric points, including rows with an email but no session, and the corresponding stored batches.
- Device summaries, skills, context sizes, session facts and retained ownership records.
- Rollups, pending rollup work, turn labels and direct deliveries.
- Annotations and page views about the person. These records match the email without case. The export omits the author and viewer IDs.
- First links to pull requests. Geared keeps the shared pull request and uses the earliest remaining link after deletion.

The commands cannot identify unrelated account IDs, aliases or anonymous sessions. They do not search free text. They leave login accounts, access tokens, team membership, shared GitHub data and activity as a viewer of other people intact. Remove access separately on the admin page.

## Backups and other copies

Deletion changes only the current database. Existing [backups](operations.md), [offsite copies](offsite-backups.md), provider snapshots, database recovery logs and previous exports can still contain the data.

1. Record which copies predate the deletion and when each copy expires.
2. Restrict access to those copies until you remove them or their retention period ends.
3. Make and verify a new backup after deletion.
4. Restore older copies only in isolation.
5. Repeat the preview, confirmed deletion and zero count check before you reconnect the restored server.
6. Remove temporary export files when you no longer need them.
