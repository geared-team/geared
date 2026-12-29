# OTLP exporter retries

The Python OpenTelemetry SDK recovered from a single HTTP 503 or 429. It lost the entire batch after HTTP 413 or a sustained failure. A lost acknowledgement caused duplicate delivery.

## What the exporters sent

The test used the Python SDK and its OpenTelemetry Protocol (OTLP) HTTP/protobuf exporters, version 1.46.2. Each exporter had a 10-second timeout. A local stub received synthetic requests on `127.0.0.1` at `/v1/logs` and `/v1/metrics`. No agent, Geared server, database or credentials took part.

Each row covers two independent batches. One contained 3 log records. The other contained 3 counter data points. The counter used delta values, which report changes since the previous collection.

The attempt counts include the first send. Times measure the interval from the first send to the last attempt in seconds. The last two columns give counts **per signal**. The stub counted every accepted copy, including duplicates.

| Stub behavior | Log attempts | Metric attempts | Log time (s) | Metric time (s) | Accepted items | Lost items |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Full buffer, 503 then 200 | 2 | 2 | 2.012 | 2.010 | 3 | 0 |
| Oversized body, 413 | 1 | 1 | 0 | 0 | 0 | 3 |
| Rate limit, 429 then 200 | 2 | 2 | 2.008 | 2.004 | 3 | 0 |
| Temporary outage, 4 disconnects before acceptance, then 200 | 5 | 5 | 3.465 | 2.932 | 3 | 0 |
| Lost acknowledgement, disconnect after acceptance, then 200 | 2 | 2 | 0.001 | 0.001 | 6 | 0 |
| Full buffer, repeated 503 | 5 | 5 | 8.037 | 8.048 | 0 | 3 |
| Outage, disconnect before acceptance on every attempt | 8 | 8 | 6.302 | 6.129 | 0 | 3 |

Both exporters returned `SUCCESS` when the stub returned 200. They returned `FAILURE` in all three rows with loss. After each original export, the test sent one new item through the same provider and shut it down. All 14 follow-up exports succeeded in one attempt each. None included an earlier item. The table excludes these follow-up requests.

## Comparison with the delivery guarantees

- [When to retry](delivery-guarantees.md#when-to-retry) requires a wait of at least 2 seconds for `Retry-After: 2`. Both exporters waited at least 2 seconds after each 503 or 429 that they retried. Repeated 503 responses with this header kept the interval near 2 seconds. The delay did not increase.
- During a connection outage, each exporter sent pairs of requests. The second request followed the first within 2 milliseconds. The waits between pairs increased. Both exporters stopped when the next delay would exceed the remaining time.
- The stub rejected bodies over 1,024 bytes to trigger 413. The log body contained 1,713 bytes and the metric body contained 1,761 bytes. Neither exporter split or retried the batch. The [Geared body reader](../lib/geared_web/body_reader.ex) uses a default limit of 64,000,000 bytes. This test did not measure that limit.
- [Replays](delivery-guarantees.md#replays) can occur when the receiver accepts a request before the connection fails. Every retry had the same body bytes as the first request. After a lost acknowledgement, the stub recorded each ID twice. These counts do not measure PostgreSQL rows or dashboard totals.
- [The CLI queue](delivery-guarantees.md#check-a-client-queue) protects hooks only. The tested SDK pipeline discarded failed logs and delta points. Without another copy, recovery cannot restore these items. Other SDKs, agents and cumulative counters can behave differently.

## Repeat the test

Run this block from the repository root with `uv` installed. It copies the [exporter probe](../scripts/test/exporter_retries.py) into a temporary directory. The package installation needs access to a Python package index. The probe clears its process environment and disables proxy settings.

```sh
work=$(mktemp -d)
cp scripts/test/exporter_retries.py "$work/probe.py"
(
  cd "$work" || exit 1
  export TMPDIR="$work" UV_CACHE_DIR="$work/cache"
  uv run --no-project --isolated --python 3.13.18 \
    --with opentelemetry-sdk==1.46.2 \
    --with opentelemetry-exporter-otlp-proto-http==1.46.2 \
    --with opentelemetry-exporter-http-transport==0.67b2 \
    --with requests==2.34.2 --with urllib3==2.8.1 --with protobuf==7.37.1 \
    python -u probe.py
)
```

Expect warnings and errors for the failures that the stub creates. Check for 14 output rows and an exit code of 0. Each row shows the signal, case, export results, accepted IDs, first body size in bytes and attempt times with outcomes. ID 3 identifies the follow-up request. The SDK varies the retry delays, so times and attempt counts can change.
