# How Geared updates reports

A rollup summarizes activity for a session. Geared stores these summaries so a report can read complete hours or days without scanning every event.

## What a report reads

Use [Geared.Rollups.all/5](../lib/geared/rollups.ex) with the authorized filters from the [query guide](design/database-queries.md). A direct query on a summary table can miss recent events and bypass access checks.

For session totals, the query combines three sources within the requested time range.

- It reads complete UTC days from `session_days`.
- It reads the remaining complete hours from `session_hours`. Pass `hours: true` when the report needs individual hours.
- It calculates partial hours from raw events. The start time counts and the end time does not.

A queue entry with a null `dirty_since` requests a full refresh. The query excludes stored rows for that session and its linked subagent threads. It calculates the totals from retained events instead. If raw events have expired, a report can omit older activity until the refresh finishes.

## How events reach reports

Ingestion records pending work in the same transaction as the events. The [queue](../lib/geared/rollups/queue.ex) distinguishes two kinds of work.

| Pending work | What readers see before the worker finishes |
| --- | --- |
| A new session or changed session facts in `rollup_queue` | The query uses raw data for the session. |
| New events with unchanged session facts in `rollup_changes` | Complete hours keep their last totals. Partial hours can include newer events. |

The [worker](../lib/geared/rollups/worker.ex) processes up to 16 sessions per batch. It replaces changed hours and combines all hours of each affected day. A late event can also change later turns or earlier savings estimates.

A PostgreSQL advisory lock permits one writer per organization. The worker removes work and writes summaries in one transaction. A failure restores the pending work. Changes that commit after the batch snapshot stay in the queue.

## Prepared Attention reports

Each node prepares [Attention reports](../lib/geared_web/attention_report.ex) for the current 7-day and 30-day periods for each organization. It waits 5 minutes between runs. Preparation requires a data cutoff, the current rollup version and a complete backfill.

Only an unfiltered request with access to the whole organization can use a prepared report. The dates and team names must still match. The page calculates the report on request if the copy is missing or more than 15 minutes old.

## Change a stored calculation

1. Increase `Geared.Rollups.version/0` in the same change as the stored calculation. Include changes to tool categories, timing limits and savings rules.
2. Leave `rollup_state.backfill_before` to the worker. Do not set it in a migration.
3. Check how the new calculation handles expired events. Use retained summaries when the raw data no longer exists.
4. Compare filtered reports before refresh, after refresh and after a historical rebuild. Include late events, partial hours and conflicting session owners. See the [rollup tests](../test/geared/rollups_test.exs).

Stop old workers before starting the new version. The worker checks the stored version under the lock. The upgrade from version 1 to 2 rebuilds spans from stored turns. The default upgrade starts a historical rebuild, called a backfill.

The worker processes history one day at a time, newest first. Reports can read raw rows for periods that still need summaries. Retention pauses deletion during the backfill.

A price change follows a separate path. `Geared.Rollups.reprice/0` saves the new price fingerprint and queues hours with complete request data in one transaction. The worker also updates the token breakdown for costs that agents report. Hours with expired requests keep their previous prices.

## Token coverage and older summaries

Version 4 counts the tokens of each request that has a cost. This includes reported costs, estimates and valid zero costs. The count includes input, output, cache reads and cache writes. For example, two requests use 10 and 990 tokens. If only the first request has a cost, coverage is 1%.

The migration adds a nullable `priced_tokens` column to `session_hours` and `session_days`. The upgrade from versions 1 through 3 queues the retained request hours even when the price fingerprint has not changed. It keeps the existing backfill position. A price update changes the cost fields without replacing earlier activity metrics.

The worker compares the retained request count with the stored count for each session hour. If requests have expired, the hour keeps its stored totals. An older hour with tokens and no measured count makes coverage unknown for the whole day and any report that includes it. An hour without tokens does not affect coverage.

`Geared.Analytics.priced/1` returns `token_coverage_exact?: false` and sets both `priced_tokens` and `share` to `nil` for unknown coverage. Reports still show the total tokens and recorded spend. A report with no tokens has zero priced tokens and no percentage.

## Design and measurements

The [rollup development log](research/rollups.md) preserves the original section numbers, query plans and timings. The [analytics study](research/analytics-study.md) compares report and refresh costs on generated data. Both records describe earlier revisions.
