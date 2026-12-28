# Two Community replicas

Keep one application replica in the bundled Compose installation. Two connected Community nodes can share committed events and recover queued rollups. The current schedulers and request limits still assume one server in several places.

## Run the local check

Use Bash, OpenSSL and a local Docker engine. Run the script from the repository root.

```sh
scripts/test-replicas.sh
```

The script builds the Community image from the checkout. To skip the build, supply a current local Community image.

```sh
GEARED_REPLICA_IMAGE=geared:local scripts/test-replicas.sh
```

The build and image pulls can require network access. The test creates an internal Docker network and a PostgreSQL 17 database in memory. It runs migrations once. It publishes no ports and mounts no host files or installation volumes. It generates a new application key and Erlang cookie for each run. It removes the containers and network on exit.

The test uses a database owner account and unencrypted connections inside the disposable network. It disables scheduled GitHub sync. It configures no external integrations.

## Results

The checkout build passed on Docker Engine 24.0.6. The script checks the following behavior.

1. Both replicas answer `/readyz`. The script separately checks peer discovery. B verifies a Phoenix token that A signed.
2. A rejects the 31st login preview check for one key. B accepts the same key. This test calls the limiter directly.
3. A holds the retention lock and PostgreSQL transaction lock 4242001. The script uses the real lock functions without deleting data.
4. B creates an ingest token and subscribes to its receipt topic. A accepts one synthetic OpenTelemetry log at `/v1/logs` over HTTP. B receives the Phoenix PubSub message and reads one committed event.
5. B gets `:busy` from the retention lock and processes zero queued sessions. The session stays in the queue. No daily summary exists yet.
6. Docker kills A without a graceful shutdown. B builds the pending daily summary, acquires the retention lock and accepts another event.
7. A restarts and rejoins. B accepts a third event. A receives the message and reads the event.

The final check counts three events, three daily session rows and three requests. A missing receipt, a failed assertion or a timeout causes a nonzero exit.

## Why the default installation cannot scale directly

- **Routing.** The Compose service binds one host port. A second copy competes for that port. A shared endpoint needs routing for HTTP and LiveView WebSockets.
- **Discovery.** Compose does not configure Erlang clustering. The test sets `DNS_CLUSTER_QUERY=peers` and gives both containers the network alias `peers`. It sets `RELEASE_DISTRIBUTION=name` and `RELEASE_NODE=geared@<container-IP>` on each server and its release commands. The nodes share `RELEASE_COOKIE`. The readiness check does not verify membership.
- **Keys and storage.** Both nodes need the same `SECRET_KEY_BASE`. Separate empty data directories generate different keys. Local backups, disk measurements and uptime describe the individual instance. The test uses an explicit shared key.
- **Database capacity.** Each node starts a main database pool and a separate two-connection rollup pool. With the default main pool of 10, two nodes use up to 24 connections for these pools. Allow additional connections for maintenance.

## Remaining limits

- **Job coordination.** PostgreSQL serializes rollup writes through a transaction lock. `Geared.Operations.exclusive/2` uses Erlang locks across visible nodes for retention and GitHub sync. Disconnected nodes can each acquire the same lock. Connected schedulers can still run the same job in sequence.
- **Notifications.** Every node starts `Geared.Notify.Scheduler`. `Geared.Notify.run/1` checks due messages, sends them and then records the result. Two schedulers can send the same message before either records it.
- **Request limits.** `GearedWeb.LoginLimit` keeps counters in one process. `GearedWeb.IngestAuth` keeps counters in a local memory table. Splitting requests across replicas can increase the total accepted rate.
- **Delivery.** Each node owns its ingest buffer. A failure before the sender receives a response can leave the commit outcome unknown. Concurrent retries can both pass the stored hash check in `Geared.Activity`. The record hash index permits duplicates.
- **Live updates.** Phoenix PubSub forwards messages to connected subscribers. It does not replay missed messages. A page can reload committed data after a disconnect. The test checks token-specific receipts, not browser reconnection or every dashboard refresh.

The test kills one application container after an acknowledged write. It does not exercise a network partition, a database failure, a host outage, mixed release versions or concurrent retries. It does not test production database roles, transport encryption, browser sessions, load balancing or external deliveries.
