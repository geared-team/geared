# Geared Community on Kubernetes

This optional chart runs one Geared pod and a private ClusterIP Service on port 4000. It requires an external PostgreSQL database and an HTTPS reverse proxy. The chart does not install either service.

Use a dedicated namespace and database. Keep credentials out of Helm values, command arguments and version control. Restrict access to Secrets, pod creation, logs and container commands in the namespace.

## Prepare PostgreSQL

Use PostgreSQL 17 with TLS. Create a dedicated database named `geared`. Give the migration login ownership of the database and the public schema. The owner must be able to install `citext`.

Create a separate login named `geared_runtime` without elevated privileges, role memberships or ownership. Use your database provider to set passwords. Run these statements as the owner in the dedicated database.

```sql
REVOKE CREATE, TEMPORARY ON DATABASE geared FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT CONNECT ON DATABASE geared TO geared_runtime;
```

The init container applies migrations and grants access to application tables and sequences on each new pod. It grants read access to migration versions. The server starts only after these steps succeed.

## Prepare Secrets

Create the namespace `geared`. Use your secret manager to create a Kubernetes Secret named `geared` in that namespace. Supply these keys without trailing newlines.

| Key | Value |
| --- | --- |
| `migration-url` | The PostgreSQL owner URL. Only the init container receives this URL. |
| `runtime-url` | The URL for `geared_runtime` in the same database. Only the server receives this URL. |
| `secret-key-base` | A stable application key. Generate it once with `openssl rand -base64 48`. |

Use URLs of the form `postgres://USER:PASSWORD@HOST:5432/geared`. Encode reserved characters in credentials. Use a hostname that matches the database certificate. Omit SSL parameters from both URLs. The chart requires `verify-full` for both connections.

For a private certificate authority, create another Secret with the PEM trust chain under `ca.crt`. Set `databaseCASecret` to its name. Otherwise, Geared uses the system trust store.

## Install

Verify the [release signatures](../../../docs/supply-chain.md). Set `IMAGE` to the complete image reference from the verified Compose file, including the SHA-256 digest. Set `HOST` to the public DNS name without a scheme, port or path.

Run these commands from the repository root. Set `CA_SECRET` only for a private certificate authority.

```bash
set -eu
values=(--set-string "image=${IMAGE:?Set IMAGE}" --set-string "host=${HOST:?Set HOST}"
        --set-string "existingSecret=geared" --set-string "databaseCASecret=${CA_SECRET:-}")
helm lint --strict ops/helm/geared "${values[@]}"
helm template server ops/helm/geared -n geared "${values[@]}"
helm install server ops/helm/geared -n geared "${values[@]}" --wait --timeout 15m
kubectl -n geared exec deployment/geared-server -c geared -- bin/geared-server doctor
```

Route HTTPS traffic on port 443 to `geared-server:4000` in the same namespace. Preserve the Host header and support WebSocket upgrades. Restrict direct access to the HTTP port. Clients behind one proxy share a login quota.

Run the setup command in a private terminal. Open the link and create the first administrator. Configure email in **Settings > Integrations** before you sign out.

```bash
kubectl -n geared exec deployment/geared-server -c geared -- bin/geared-server setup
```

## Upgrade and recover

1. Pause ingestion. Record the current chart, image digest and Secret versions.
2. Stop the server with `kubectl -n geared scale deployment/geared-server --replicas=0`. Wait for the pod to exit.
3. Back up PostgreSQL and the matching application key. Test recovery separately. Files in the pod disappear when Kubernetes replaces it.
4. Verify the new image. Set `IMAGE` and rebuild the Bash `values` array above.
5. Run `helm upgrade server ops/helm/geared -n geared "${values[@]}" --wait --timeout 15m`.
6. Check the server with the doctor command. Verify historical totals and a new event before you resume ingestion.

For a failed migration, inspect `kubectl -n geared logs deployment/geared-server -c migrate`. A Helm rollback cannot reverse database changes. Stop the pod before recovery. Restore the database, matching Secrets and previous chart with its original image digest.

After a credential change, restart the pod with `kubectl -n geared rollout restart deployment/geared-server`. Keep the application key stable across upgrades.

## Availability limits

The Deployment uses `Recreate`. Upgrades interrupt service. Do not scale above one replica or connect another deployment to this database.

Multiple replicas need tests for migration coordination, shared keys, node failure and recovery of pending ingestion writes. Login limits and ingestion buffers use local process state. Scheduled job locks depend on connected Erlang nodes. The chart does not configure node discovery. Verify that each job runs once and that live updates reach clients on every node before supporting multiple replicas.
