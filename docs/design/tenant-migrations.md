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

Insert the approved organization through `Storage.provision!/1` in the approval transaction. The PostgreSQL trigger copies the current shared tables from public. It creates a local `schema_migrations` table and records the shared versions that the copy includes. Existing tenants start with an empty version table at the baseline. Ecto never runs earlier migrations on a tenant.

The copy uses an explicit table list to exclude control data. For a new, renamed or removed table, update the provisioning function in a new Cloud migration. Include any required initial rows or objects that PostgreSQL does not copy with `LIKE INCLUDING ALL`. Test an existing organization and a new organization.

The migration role owns the schemas and tables. The runtime role needs read access to `public.tenant_schema_versions` and each tenant version table. Tenant logins cannot change the version tables.

## Failure and retry

Ecto upgrades public first. The runner records the public versions and their scope in `public.tenant_schema_versions`. Registration takes a shared lock on the public migration table. Registration fails if the recorded versions differ from the public versions. Retry registration after the upgrade.

The runner applies pending shared versions to each registered prefix. Transactional migrations record their version in the same transaction as their changes. Readiness stays false while any registered schema lacks a required version.

Migration `20261228225354` is an exception. It drops old indexes concurrently to avoid blocking writers. A stop after a drop can leave the version unrecorded. Run the migration again to finish the remaining drops and record the version. The migration skips indexes that no longer exist.

Correct the cause of a failure. Run the same migration command again. Ecto skips completed versions, even when public has no pending migrations. Use a new forward migration for corrections to applied changes. The rollback command only affects public.

## Database roles

Use a dedicated Cloud runtime role. The bundled Compose grant check rejects existing grants outside the public schema. It cannot manage these Cloud permissions.

For existing schemas, the grant migration finds roles with a direct insert grant on `public.organization_storage`. For new schemas, the registration trigger grants read access to the login that runs the insert. If you change the runtime login, grant schema usage and version table reads on existing schemas to the new login. Restrict writes to `public.tenant_schema_versions` and all `schema_migrations` tables to the migration role.
