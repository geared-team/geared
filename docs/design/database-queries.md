# Database queries

Use the same query modules in Community and Cloud. Keep Cloud membership and invitation logic in `GearedCloud`.

## Choose the context

| Task | Module |
| --- | --- |
| Convert local reporting dates, boundaries and chart buckets | `Geared.Analytics.Calendar` |
| Find the newest event for an organization or a filtered view | `Geared.Analytics.Freshness` |
| Apply session access filters to candidate rows | `Geared.Analytics.SessionScope` |
| Read a report from one consistent database snapshot | `Geared.Analytics.ReportSnapshot` |
| Queue a session or changed hours | `Geared.Rollups.Queue` |
| Read or update the rollup version and backfill progress | `Geared.Rollups.State` |
| Issue, resend, revoke or accept a member invitation | `GearedCloud.MemberInvitations` |

Keep database access out of views and chart components. Return named values from the context. Give each calculation one owner so pages and exports use the same rules.

## Write the query

Use Ecto schemas and changesets for records. Use `Ecto.Query` for filters, joins, grouping and subqueries. Use `Repo.transact/1` for changes that must succeed together.

Use a small Ecto fragment for a PostgreSQL expression when necessary. Bind values as parameters. Keep SQL for operations that require PostgreSQL features such as transaction settings and table locks.

Existing rollup reports use `Geared.Rollups.all/5`. The query uses raw events for partial hours and invalidated sessions. Other pending changes can leave complete hours at their last totals. See [how Geared updates reports](../rollups.md). Preserve these rules and the access checks when you replace a report. A query on the aggregate table alone can omit recent activity.

## Verify a change

Use the selected tenant repository. Capture the tenant with `Geared.Tenant.wrap/1` before starting a task that reads data.

Check the relevant filters, empty periods, pending rows and access restrictions. Compare totals before and after a change to an aggregation. Run `mix precommit` to check both editions.
