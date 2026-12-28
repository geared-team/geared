# Import historical telemetry into Geared Community

Use `bin/geared-import` for an original OpenTelemetry Protocol (OTLP) JSON request from a trusted exporter. Each file must contain one request. Keep the original request boundaries and attributes.

## Check the source

- For logs, use [a request with `resourceLogs`](../test/support/fixtures/claude_logs.json). Geared uses the observed time if the event time is absent or zero.
- For metrics, use [delta sums](../test/support/fixtures/claude_metrics.json) or [delta sums and histograms](../test/support/fixtures/codex_metrics.json). Set the exporter to delta mode before collection. The original `aggregationTemporality` must equal `1`. Geared reads the histogram sum and count.
- Use the original timestamps in Unix nanoseconds. Geared stores microseconds. The command rejects future records and records before the first complete hour of the raw retention window.
- Each request can contain up to 1,000 records and 4 MiB of JSON. Each resource object can use up to 16 KiB after JSON encoding.
- Use string, integer, double, Boolean or array attribute values. The importer checks the request structure and fields that Geared uses. It does not validate every OTLP field.

The command does not accept dashboard CSV files, person exports, transcripts, hook events, traces, protobuf, JSON Lines, gauges or cumulative metrics. Use [backup and restore](operations.md) to move a complete installation.

## Preview and import

The command uses the database access of the Geared container. It trusts the identity and team attributes in the file. It does not apply a person or team token. Check the source, session IDs and ownership before import. Never import data that a person asked you to delete.

1. Make and verify a backup.
2. Pause live telemetry and wait for pending writes to finish. Leave the Geared container running.
3. Preview the request without writing rows.

```sh
docker compose exec -T geared bin/geared-import < request.json
```

4. Check the signal, record count and time range. The preview includes duplicates.
5. Apply the same file.

```sh
docker compose exec -T geared bin/geared-import --apply < request.json
```

6. Check the exit status and the `inserted` and `skipped` counts. Their sum must equal `records`.
7. Resume telemetry. Allow the rollup worker to process the affected sessions before checking historical totals.

Geared writes the normalized records, session facts and pending rollup work in one transaction. It keeps only approved attributes. It does not store a copy of the request. Keep the original file private. The command does not create accounts or recover missing session links.

## Retry safely

If the command stops before you receive a result, repeat the same file. Geared checks stored record hashes and unique source IDs. After a successful import, a repeat should report zero inserted rows. Equal records within one request can represent separate events. Geared preserves their occurrence numbers.

The command serializes imports. Live ingestion does not share that lock. Keep live uploads paused during the import.

Duplicate detection needs the original records and matching stored identities. It cannot reliably match older rows without hashes, altered batches or records that a token assigned to another identity. Deleted or expired rows no longer provide hashes. Extending retention cannot recover those hashes. Do not import a period that has only summary data.

If the command reports `invalid_request`, check the original export against the supported formats and limits. For `database_not_ready`, check the database and migrations. A failure in one file does not undo earlier files.
