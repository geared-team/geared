# Ingestion delivery guarantees

Geared waits for PostgreSQL to confirm a commit before it acknowledges data. Keep PostgreSQL synchronous commits and disk synchronization enabled. The guarantee depends on the database and its storage.

## What HTTP 200 means

- For OpenTelemetry Protocol (OTLP) requests to `/v1/logs` and `/v1/metrics`, PostgreSQL committed the scrubbed payload. This rule applies to JSON and protobuf. If Geared cannot derive or insert the activity rows, it can store the payload alone. A later derivation can use only the fields that Geared kept.
- For `/v1/hooks`, PostgreSQL committed the hook transaction. Geared stores selected facts and discards the original body. A replay or a hook with no supported facts can add zero rows.
- For `/v1/hooks/batch`, check each ID in the response. Geared acknowledges only the IDs in `accepted`, including replays. Keep the events in `rejected` for correction. The batch endpoint writes directly to PostgreSQL. It can split a failed batch into separate transactions.

## When to retry

Keep the data until Geared acknowledges it.

- Retry after a connection failure, a timeout, HTTP 429 or HTTP 503. Wait at least the number of seconds in `Retry-After`. Increase the delay for repeated failures without that header.
- For HTTP 413, reduce the batch size before you send it again. Geared limits both the received and decompressed bodies to 64,000,000 bytes.
- CLI 0.6.3 splits oversized batches. If one event still exceeds the limit, the CLI keeps it for manual retry. Check `geared retry --dry-run --json` before you run `geared retry`.

The sender determines how long retries continue. The [Python OpenTelemetry exporters](exporter-retries.md) discarded a batch after HTTP 413 or a sustained outage. The [Geared CLI](cli-retries.md) retained queued hooks across outages. Version 0.6.3 can silently discard input over 4 MiB before it reaches the queue. Version 0.6.4 reports this loss in `geared status` and `geared doctor`.

By default, Geared groups OTLP requests and single hooks for up to 1 second before a write. A batch can start sooner when 1,000 rows are ready. A busy database can delay the write. Geared returns HTTP 503 if the buffer is full, the write fails permanently or the caller waits 5 seconds without confirmation.

The buffer retries pending writes. A timeout does not cancel a write. An abrupt stop can lose requests that remain only in memory. If the sender discards those requests, Geared cannot recover them.

## Check a client queue

Community administrators can check **System health**. Cloud administrators can check **Data health**. Each report shows the queue for one destination before the client sent the batch. The pending count includes that batch and delayed events. The report can be stale if the client loses its connection.

Run `geared status` on the machine for current counts. Run `geared doctor` to check local writes. A hook that cannot save an event tries to record the loss locally. Older clients can omit the queue report.

Claude Code and Codex send native OpenTelemetry requests directly. The CLI queue protects hook events only. A temporary worker cannot receive requests after it exits.

## Replays

PostgreSQL can commit before the sender receives a response. Part of a hook batch can also commit before another part fails. Retry unconfirmed events with the original data.

- Keep the original ID and `x-geared-time` for each batch event. For single hooks, supply the original event time. Without it, Geared can assign a new time on each attempt.
- Resend the same OTLP body. A replay can add another scrubbed payload. PostgreSQL accepts each record hash once per table, even when requests overlap. The upgrade keeps historical duplicates and their totals.

Delivery can include duplicates. Acknowledgement does not guarantee that a dashboard already shows the data or that retention will keep it indefinitely.

## Rotate an ingestion token

1. Create a second token for the same owner and team. Keep the old token active.
2. Pause the agents. Run `geared status` on each device.
3. Let the queue drain with the original credentials. Resolve errors before you change the token.
4. Run `geared install --server https://ingest.example.org --token-stdin < /private/new-token` with your actual destination.
5. Restart the agents. Check the destination with `geared doctor`.
6. Send a new event. Verify its receipt in Geared for each device.
7. Revoke the old token after all devices switch.

CLI 0.6.1 keeps the saved server on reinstall. A new installation without an explicit server uses Geared Cloud. Queued events stay with their original credentials. Restore those credentials to drain an old queue before revocation. If a token leaks, revoke it immediately and preserve the queue for review.

## Server checks on 29 December 2026

The Community and Cloud tests used synthetic data and a local PostgreSQL database.

- A full one-row buffer returned HTTP 503 and `Retry-After: 2` for logs and metrics. Neither request added a payload. After the flush, two sends of each body produced five payloads including the original. The database held two events and eight metric points.
- Both editions rejected 64,000,001 bytes with HTTP 413 on the logs, metrics and hook batch endpoints. The loopback tests used both plain and gzip bodies. No payload reached the database.
- A zero request quota returned HTTP 429 and `Retry-After: 11` during the test. The delay depends on the remaining time in the quota window. After the test restored the quota, two identical log requests returned HTTP 200. They produced two payloads and one event.

Run the [buffer and size regression tests](../test/geared_web/controllers/ingest_recovery_test.exs) with `mix test test/geared_web/controllers/ingest_recovery_test.exs`.
