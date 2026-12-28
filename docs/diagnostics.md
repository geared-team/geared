# Check a Geared installation

Run these commands in the Compose project directory. Use the same release as the server. Each command returns exit code 0 on success. Check the exit code before you use the output.

## Check readiness

```sh
docker compose exec -T geared bin/geared-server doctor --json
```

The command prints one JSON object. `ready` means the database answered, all required migrations ran and the initial rollup state exists. Pending rollups do not prevent readiness.

A ready server reports system measurements, device counts, the active token count, receipt times, the last local backup and rollup progress. A receipt time cannot show data that remains on a device.

If `ready` is false, the command returns exit code 1. Check the database and migrations. If the object also contains `"error":"report_unavailable"`, check the server process and its logs.

## Validate the configuration

```sh
docker compose exec -T geared bin/geared-server config validate
```

The command loads the runtime settings in a separate process. It checks the application key length, URL scheme, ports, database host, database name and pool size. It needs the existing application key or an external key. It does not create a key, connect to the database or test external services.

## Verify a local backup

Use a trusted archive. Replace the example name with a name from the backup list.

```sh
docker compose exec -T geared bin/geared-server backup list
docker compose exec -T geared bin/geared-server backup verify geared-EXAMPLE.tar.gz
docker compose exec -T geared bin/geared-server backup verify - < ./geared-EXAMPLE.tar.gz
```

The first verification command reads the backup directory. The second reads standard input. Allow temporary space for the dump and, for standard input, the archive.

Geared checks the manifest, key fingerprint and dump checksum. Supply the original external key if the archive omits the key. The PostgreSQL tool `pg_restore` reads the dump without executing its SQL. The command leaves the database and installed key unchanged.

Checksums cannot identify the sender. Run an [isolated restore](operations.md#restore-a-backup) to test recovery.

## Check maintenance

```sh
docker compose exec -T geared bin/geared-server maintenance status
```

Check the 10 most recent job results, queue counts, rollup progress, retention period, scheduled GitHub sync and last local backup. A retention period of `nil` means Geared keeps all raw data. Job history shows completed attempts. It does not show running jobs.

## Collect a support bundle

```sh
umask 077
docker compose exec -T geared bin/geared-server support bundle > geared-support.json
```

The bundle contains one JSON object. Geared includes only these fields.

- Readiness and the release version
- Database size, client TLS and superuser flags
- Free disk space and local backup presence
- Pending rollups and queue counts
- SMTP and GitHub configuration flags
- Server uptime and memory use

Geared omits unavailable measurements.

The bundle excludes logs, individual records, names, addresses, paths, credentials and job history. Review the file before sharing it. The command does not upload the file.
