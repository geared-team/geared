# Cloud tenant migrations

The original organization uses the public schema. Each row in `public.organization_storage` identifies a tenant schema. The migration includes suspended organizations.

Run `GEARED_EDITION=cloud mix ecto.migrate` with the migration role. The release uses the same upgrade through `Geared.Release.migrate/0`. Both editions use the [installation baseline](../releases.md#database-baseline) only for new databases.

## Where to put a migration

- Put shared changes in `priv/repo/migrations`. Use a version later than `20261227030710`, the last migration in the initial tenant schema.
- Put control tables, role changes and provisioning changes in `cloud/priv/repo/migrations`. These migrations run only in public.
- Use a unique timestamp across both directories. The release records the Cloud filenames in `cloud_files` before it merges the directories.
- Use Ecto migration commands for tables and indexes. Pass `prefix: prefix()` to repository operations inside a shared migration. Raw SQL does not inherit the Ecto prefix.
- Keep shared changes transactional. A tenant migration must work after the public upgrade completes.

## Registration

Call `Organizations.reserve/1` with an approved request. One Ecto transaction creates the organization, provisions storage, creates the database login and adds the owner. A failure rolls back all four steps.

`Storage.provision!/1` calls a restricted PostgreSQL function that copies the current shared tables from public. It creates a local `schema_migrations` table and records the shared versions that the copy includes. Existing tenants start with an empty version table at the baseline. Ecto never runs earlier migrations on a tenant.

The copy uses an explicit table list to exclude control data. For a new, renamed or removed table, update the provisioning function in a new Cloud migration. Include any required initial rows or objects that PostgreSQL does not copy with `LIKE INCLUDING ALL`. Test an existing organization and a new organization.

The migration role owns the schemas and tables. The runtime role needs read access to `public.tenant_schema_versions` and each tenant version table. Tenant logins cannot change the version tables.

## Failure and retry

Ecto upgrades public first. The runner records the public versions and their scope in `public.tenant_schema_versions`. Registration takes a shared lock on the public migration table. Registration fails if the recorded versions differ from the public versions. Retry registration after the upgrade.

The runner applies pending shared versions to each registered prefix. Transactional migrations record their version in the same transaction as their changes. Readiness stays false while any registered schema lacks a required version.

Migration `20261228225354` is an exception. It drops old indexes concurrently to avoid blocking writers. A stop after a drop can leave the version unrecorded. Run the migration again to finish the remaining drops and record the version. The migration skips indexes that no longer exist.

Correct the cause of a failure. Run the same migration command again. Ecto skips completed versions, even when public has no pending migrations. Use a new forward migration for corrections to applied changes. The rollback command only affects public.

## Database roles

Use a dedicated Cloud runtime role. The bundled Compose grant check rejects existing grants outside the public schema. It cannot manage these Cloud permissions.

Migration `20261229103434` replaces direct insert grants on the two registry tables with execute grants on the corresponding functions. First deploy the compatibility version from commit `94918f2e` to every Cloud node. Then deploy the migration. The compatibility version holds a read lock on the registry while it selects and uses the correct provisioning method. The migration publishes its version in the same transaction. Roll back the application only to the compatibility version or later.

Cloud uses a PostgreSQL advisory lock to serialize Ecto migrations. Use a direct connection for migrations. A transaction pool cannot keep the session lock across transactions.

For a new runtime role, grant `EXECUTE` on `public.provision_geared_storage(bigint)` and `public.create_organization_role(bigint, text, text)`. Keep these grants off tenant logins. The storage function grants the calling login read access to the new version table. If you change the runtime login, grant schema usage and version table reads on existing schemas to the new login. Restrict writes to `public.tenant_schema_versions` and all `schema_migrations` tables to the migration role.
