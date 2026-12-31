# From agent activity to a chart

```mermaid
flowchart TD
  A[Agent hooks and OpenTelemetry] --> B[IngestAuth checks the token and selects the organization]
  B --> C[HookController and OtlpController]
  C --> D[Ingest prepares the payload and rows]
  D --> E[Ingest.Buffer groups writes by organization]
  E --> F[PostgreSQL transaction]
  F --> G[Events, metric points and session facts]
  F --> H[Pending sessions and changed hours]
  F -->|After commit| I[HTTP success]
  H --> J[Rollups.Worker]
  G --> J
  J --> K[Hourly and daily summaries]
  G --> L[Analytics queries]
  K --> L
  M[GitHub pull request sync] --> N[Outcomes]
  N --> L
  O[Access scope, dates and filters] --> L
  L --> P[LiveView tables and charts]
  L --> Q[CSV export]
```

## Follow a request

1. Start with `GearedWeb.IngestAuth` and check the token scope and organization.
2. Find the request in `GearedWeb.HookController` or `GearedWeb.OtlpController`.
3. Follow `Geared.Ingest.accept/4` or `accept_hook` to the write path.
4. Check the transaction result before you check the summaries.
5. Compare the report filters with the export filters.

The buffer keeps each request intact. It counts pending rows and writes in progress against the same limit. An empty buffer can accept one oversized batch. A timeout can occur before the database finishes a write. See [delivery guarantees](delivery-guarantees.md) before you retry.

## Check a report

`Geared.Rollups.Worker` refreshes sessions and changed hours. Reports can read raw rows for partial hours and sessions without a complete summary. See [the aggregation rules](rollups.md).

GitHub supplies pull request outcomes separately. A session count and a merged pull request count can differ. See [delivery metrics](delivery.md).

The token cost estimate uses request data. The separate enterprise report reads provider totals. Keep currencies and credits separate.

The sessions page requests one page of rows. The cost export reads all matching groups. It expands the groups into token types as the client receives the CSV.

## Keep organizations separate

Community uses the default repository. Cloud selects storage for the active organization. Use `Geared.Tenant.wrap/1` to pass that selection to a new task that reads organization data.

Check the current organization binding before a delayed GitHub task uses an installation token. Read [Cloud organization boundaries](design/cloud-organizations.md) before you change shared tables or background tasks.

## Verify a change

Run `mix lint.ci` for each edition. Set `GEARED_EDITION=cloud` for Cloud. The default edition is Community.

The check runs selected Credo and ExSlop rules. It rejects dependency cycles with at least two compile dependencies. Run `mix xref graph --format cycles --label compile` to inspect cycles with one compile dependency.

Run `mix credo suggest --strict --all` for the full review. Check the context of each finding. A path that the compiler reads can differ from the path a release uses.

Run `mix precommit` to verify both editions. The metric reconciliation tests in `test/geared_web/metric_agreement_test.exs` compare filtered pages, chart values and exports.
