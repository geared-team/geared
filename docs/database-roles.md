# PostgreSQL roles

## Bundled PostgreSQL

Use a dedicated database for Geared. Compose reserves the `geared_runtime` role and manages access to all tables and sequences in the `public` schema.

- The `db` service keeps the PostgreSQL administrator account `geared`. The `db_password` volume contains its password.
- The `migrate` service uses `geared` to apply migrations and set grants. Compose starts the server only after this service succeeds.
- The `geared` server mounts only the `runtime_password` database credential. It uses `geared_runtime` for requests, background jobs, checks and backups.

The server can read and change application rows. It can read migration versions and use and read sequences. It cannot change migration versions, create permanent or temporary tables, truncate tables or assume the administrator role.

## Upgrade and restore

1. Stop the old installation and take a [cold snapshot](releases.md).
2. Keep the original `db`, `db_password` and `data` volumes and any external application key.
3. Run `docker compose up -d --wait` with the new release.
4. Run `docker compose exec geared bin/geared-server upgrade check`.

Compose keeps existing random administrator passwords. If the password file is missing or contains the original password `geared`, PostgreSQL sets a random password before it accepts network connections. Compose generates a missing runtime password and applies it during migration.

The migration resets direct grants on the database, public schema, tables and sequences. It rejects a runtime role with elevated attributes, other role memberships, owned objects or remaining direct grants. Inspect the role with `docker compose exec db psql -U geared -c '\du geared_runtime'`. Resolve unexpected grants or ownership before you retry.

Follow the [restore procedure](operations.md) with an empty database and a fresh data volume. Use the same release that created the archive. For releases with the migration service, run the restore as the administrator.

```sh
docker compose up -d --wait db
docker compose run --rm --no-deps -T migrate bin/geared-server restore - < "$ARCHIVE"
docker compose up -d --wait
```

The last command applies pending migrations and grants access to the restored tables. For older releases, restore with their original Compose file before you upgrade.

## External PostgreSQL

Compose passes `GEARED_DATABASE_URL` to the server as `DATABASE_URL`. Only the migration service receives `GEARED_MIGRATION_DATABASE_URL` as its `DATABASE_URL`. If you omit the migration URL, both services use the existing external URL. Compose skips bundled role management for external databases.

Community migrations recreate the tables in the `geared_demo` schema. External database owners must apply the grants below after each upgrade or restore. Cloud does not use this schema.

Outside Compose, each process uses its own `DATABASE_URL`. On Fly, supply the owner URL to the release command and the runtime URL to the server through separate environments. A shared application secret gives both processes the same credentials.

1. Create a dedicated database and an owner login that can install the `citext` extension.
2. Create a separate login named `geared_runtime` without elevated attributes, memberships or ownership.
3. Set both URLs for the same database. Configure [database TLS](operations.md#connect-to-external-postgresql) for both services.
4. Run `docker compose run --rm --no-deps migrate` with the owner URL in `GEARED_MIGRATION_DATABASE_URL`.
5. Apply these grants as the owner after each migration or restore. Replace `geared` with the database name.
6. Start the server with the runtime URL in `GEARED_DATABASE_URL`.

```sql
REVOKE CREATE, TEMPORARY ON DATABASE geared FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT CONNECT ON DATABASE geared TO geared_runtime;
REVOKE EXECUTE ON FUNCTION public.refresh_geared_demo() FROM PUBLIC;
GRANT USAGE ON SCHEMA public, geared_demo TO geared_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public, geared_demo TO geared_runtime;
GRANT TRUNCATE ON ALL TABLES IN SCHEMA geared_demo TO geared_runtime;
REVOKE INSERT, UPDATE, DELETE ON schema_migrations FROM geared_runtime;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public, geared_demo TO geared_runtime;
```

The revocations from `PUBLIC` affect all users of the database. Check other grants from your provider before you start the server.
