# Incremental analytics refresh

At `5718511`, Geared already updates session facts on insert and rebuilds summaries for affected sessions. Keep the session as the unit of correction. Reduce work first for measures that depend only on one hour. Preserve the full history calculation for measures that depend on event order.

This review uses local source files only. It does not measure production load or database performance. Paths start at the repository root.

## From a request to a completed batch

1. The OpenTelemetry and hook controllers call `Ingest.accept/3` and `accept_hook/3` for single submissions. The memory buffer normally flushes after 1 second or at 1,000 rows. A successful response can precede storage. A crash can lose buffered data. The hook batch endpoint calls `hook_batch/2` and waits for storage. See `lib/geared_web/controllers/otlp_controller.ex`, `lib/geared_web/controllers/hook_controller.ex` and `lib/geared/ingest/buffer.ex`.
2. In `lib/geared/ingest.ex`, `store/2` writes payloads and derived events or metric points in a transaction. On failure, it can retry individual items. A payload can survive without derived rows. Replay through `derive/1` uses the same activity insert path. Hooks also write skill lists and session context totals. The latest event time wins for context totals.
3. In `lib/geared/activity.ex`, `Activity.insert/2` removes known record hashes and repeated hashes in the batch. The hash index permits concurrent duplicates. Only rows that the insert returns contribute to incremental facts and queue entries. The transaction also updates first links for pull requests. A rollback leaves no pending work for those inserts.
4. In `lib/geared/activity/session_facts.ex`, `add_inserted/2` reads the inserted IDs and appends a row only when the merged facts change. `merged_sql/1` takes the earliest event time excluding signals, the logical OR of flags and the maximum of other fields. OpenTelemetry team and person take precedence in summaries. A Codex hook can establish a parent for a different session ID.
5. In `lib/geared/rollups.ex`, `enqueue_inserted/2` records the earliest affected UTC hour per session in `rollup_queue.dirty_since`. A new or changed fact sets this field to `NULL`. This value requests a full refresh. Both `invalidated/0` and `refresh_batch/1` include children of those sessions. Children keep their own identity but inherit the main session's mode and delivery flags.
6. In `lib/geared/rollups/worker.ex`, each tick checks definitions, initializes signals, checks prices, drains a batch and builds one day of history. A full batch triggers another tick immediately. The normal interval is 2 seconds. Backfill uses a delay of at least 1 second when more days remain.
7. In `lib/geared/rollups.ex`, `run/1` takes a PostgreSQL advisory lock for the transaction. It selects up to 16 sessions by oldest queue ID and combines duplicate work for the rest. A full refresh takes precedence over the earliest hour. Queue removal, replacement rows and `refreshed_at` commit together. Inserts that commit after the queue statement takes its snapshot remain eligible for the next batch.

## What changes when an event arrives late

The following rules come from `refresh_batch/1`, `refresh_hours/2`, `refresh_history/2` and `build/2` in `lib/geared/rollups.ex`.

| Input | Current work | Reason |
| --- | --- | --- |
| An existing session receives a request with unchanged facts. | Replace sessions' hourly totals, models, tools, source counts and health signals from the affected hour onward. Rebuild days from the start of that UTC day. | The request can change a completed hour. The day also needs the earlier hours. |
| An earlier event moves `first_at`, or a hook supplies the first tool size. | Rebuild all available hours for the affected sessions. | Request age depends on the session start. Hook sizes change which tool sizes count across the session. |
| A parent receives a late commit, or a thread gains a parent. | Rebuild the affected sessions and their dependent threads. | Earlier hours can change delivery status or the number of distinct main sessions. |
| A result supplies a command, or a decision closes a prompt. | Rebuild decisions and prompts across the available session history, even for ordinary inserts. | The matching call can occur in another hour. A decision can move a prompt to a different hour. |
| A prompt, stop or request arrives out of order. | Rebuild turns, human activity intervals and savings across the available history. | Adjacent turns can change. Later requests can change the savings from earlier tool output. |

For example, a decision at 10:58 UTC can gain a command from a result at 11:02 UTC. Rebuilding only the hour of the result leaves the earlier decision under the wrong command. A fixed delay before closing an hour cannot prevent this error.

## How reports read pending work

`Rollups.all/5` in `lib/geared/rollups.ex` divides each window into disjoint parts. The start is inclusive and the end is exclusive. `days_source/1` uses complete UTC days, then complete hours on either side. Partial hours and history before `backfill_before` use raw rows. Queries with `hours: true` skip day summaries.

An ordinary pending insert leaves completed summaries visible. Partial hours can already include the insert. A full invalidation excludes stored rows for that session and its children. The same builders calculate replacements from raw data until the batch commits. `Rollups.status/0` reports the last completed batch and pending work. Neither that timestamp nor the newest event proves that every report includes every insert.

- `lib/geared/analytics.ex` counts distinct roots in `headline/1` and groups hours in the dashboard time zone in `series/2`. Pull request output also reads link events and current GitHub rows. `lib/geared/notify/digest.ex` uses the home page comparison for the weekly digest.
- In `lib/geared/rollups.ex`, turn and span queries rebuild unbuilt sessions before selecting overlapping intervals. In `lib/geared/analytics/timing.ex`, `human_seconds_windows/2` combines overlapping intervals per person, including across teams. Adding session durations would count concurrent work twice.
- `lib/geared/analytics/savings.ex` combines stored savings with a separate calculation for unbuilt sessions and incomplete hours. `lib/geared/analytics/alerts.ex` and `lib/geared/analytics/health.ex` use `split/1` and `unbuilt_sessions/0`. Their initial build has a separate `signals_ready` flag.
- `lib/geared_web/freshness.ex` uses raw events for the organization and summaries for a filtered view. `lib/geared_web/date_range.ex` keeps the organization cutoff for the window and tracks the view cutoff separately. Local calendar boundaries and previous periods can differ from fixed UTC durations.

### Access and filters

`lib/geared/accounts.ex` sets the allowed filters in `analytics_filters/3`. A member can see team totals but can request only their own person report. The `visible` field separately limits individual results. `lib/geared_web/access.ex` prevents a page from loading unknown teams when teams are enabled.

`lib/geared/analytics/query.ex` compares team names in lower case and resolves display names separately. Raw queries can filter event attributes. The rollup path applies team, person and agent filters to session ownership for stored rows and raw replacements. A hook without a person can acquire one from later telemetry.

Apply authorization before each report lookup and export. Keep `:all` distinct from an empty team list. Include the effective team set, person, agent, visibility, exact window, time zone and comparison period in any shared result key. Recheck team names and permissions when they change. Invalidate both the old and new owner's results after a correction.

### Updates to open pages and prepared reports

`Activity.broadcast/1` in `lib/geared/activity.ex` combines notifications on one topic per node over a default interval of 10 seconds. Ingest, GitHub sync and the rollup worker share this mechanism. The worker sends a message after a nonempty batch or when backfill returns `:more`. A final backfill step alone can return `:done` without a message.

The date range hook updates freshness on `{:ingested, source}` for loaded pages. In `lib/geared_web/live/dashboard_live.ex`, the page reloads totals and series and starts separate tasks for breakdowns and findings. These queries can observe different commits. The message identifies one source even when several sources changed.

`lib/geared_web/attention_report.ex` prepares the current 30-day and 7-day organization reports on each node. It reads each report in one read-only transaction with repeatable read isolation. It replaces the local in-memory copy after commit and waits 5 minutes after each pair. A failed refresh leaves the previous copy available.

The cache requires unrestricted visibility, no filters, matching dates and team names, and a current period. Both report age and cutoff lag must fall within 15 minutes. A hit uses the saved cutoff and summary status. The page calculates misses on demand. `lib/geared_web/live/attention_live.ex` also checks the cache for the supervision export and rejects member exports. Ingest messages do not evict these reports.

## Recommended changes

### 1. Limit incremental work to independent facts

Keep the existing transaction and queue. Start with exact session and UTC hour pairs for request counts, token totals and cost when session facts stay unchanged. Preserve every affected hour during queue compaction. Replace each affected group from its inputs and rebuild the corresponding days from all their hours. Delete groups that become empty. Keep the current full refresh as the fallback for unknown dependencies.

Preserve the distinction between missing cost and zero cost. Keep reported cost, estimated cost, priced request counts and token types separately. Sum only delta metric values as `build("session_hours", filter)` does. Compute distinct roots, rates, interval unions and percentiles after filtering. Store the inputs for these calculations.

Use event time to locate affected hours and queue identity to track work. Never discard a row because its time precedes the newest event. Keep the session history rebuild until a narrower calculation reproduces cross-hour matches and adjacent turns. Check concurrent replay separately because the hash lookup cannot guarantee unique storage.

### 2. Track corrections outside the insert path

The fact merge can add evidence but cannot retract a flag or remove a previous maximum. `SessionFacts.refresh/1` and `rebuild/0` use the same merge. For an edit or deletion, capture both session IDs, times, owners and roots before and after the change. Recompute affected facts from complete evidence and replace obsolete facts in the same transaction as invalidation. Include children of both roots.

Track other inputs explicitly. A skill list can affect health and savings. A context update replaces cumulative totals. Neither side table independently calls `enqueue_inserted/2` in `lib/geared/ingest.ex`. Queue affected calculations when these writes change their inputs, even if the event insert returns no rows.

In `lib/geared/outcomes.ex`, `upsert/1` updates pull requests and `refresh_first_links/1` accepts earlier links. A GitHub edit can change delivery reports without a newer event. Record changes to affected URLs and both reporting periods. Recompute the earliest remaining link if an edit removes the first link.

### 3. Protect summaries before raw data expires

`lib/geared/retention.ex` keeps all raw data by default. With a limit, it skips deletion during backfill and keeps commit and pull request events. It deletes old events, metric points, skills, contexts and unreferenced old payloads in batches of 10,000 rows. It does not check the ordinary refresh queue.

`Rollups.retention_limit/0` rounds the cutoff up to a complete UTC hour. Refresh preserves earlier summaries, rebuilds the boundary day from all its hours and splits spans at the cutoff. `refresh_retained_owners/1` updates older team and person fields. It cannot reconstruct historical request ages, root links or prices from missing inputs.

A queued hour can expire before refresh. A full invalidation can temporarily hide older summaries because the raw replacement lacks those events. An increase in the retention period can also move the calculated cutoff into previously deleted history.

Persist the earliest complete raw hour independently of the setting. Coordinate deletion with the worker and confirm summary coverage before advancing that boundary. Keep older summaries available under verified current ownership. Suppress results if ownership cannot be verified. Mark partial hours and corrections without sufficient evidence as incomplete. Count late rows beyond the boundary separately. Never replace a complete historical total with a partial replay.

### 4. Publish report changes after commit

Record a revision in the transaction that changes each report input. Include raw changes, completed summaries, final backfill completion and GitHub updates. Use notifications to trigger a revision check. A missed message must not prevent recovery on the next read. Combine affected ranges across notifications and include previous comparison windows.

Keep the last complete authorized result while a replacement builds. Publish related values together from one consistent snapshot. Discard results from older requests after a filter change. Show the source cutoff, pending summary work and report preparation time separately. Refresh prepared reports when dependencies change and retain the timer for recovery.

### 5. Recalculate rollout comparisons from evidence

In `lib/geared/annotations/reach.ex`, reach counts distinct users who also belong to the active population. Model requests, skill runs, automatic rule decisions and configuration events supply different evidence. Configuration reach still reads raw events. Preserve the configuration fingerprint and its time before expiry if historical reach must remain available.

Recalculate both populations when late data changes activity or usage. Keep the configured reach threshold and its version. Zero active people must wait. A missing rollout has unknown reach. Invalidate both windows after an annotation changes date, team, person or target. Include other annotations whose comparison teams change.

`lib/geared/annotations/comparison.ex` uses equal periods limited by the data cutoff. `lib/geared/annotations/impact.ex` uses complete weeks anchored to the change hour through `lib/geared/analytics/team_weeks.ex`. Recompute affected comparison weeks and the impact estimate. Do not add weekly percentages or substitute calendar weeks.

### 6. Deploy new definitions safely

`Rollups.upgrade/0` rebuilds human time from stored turns for the upgrade from version 1 to version 2. Other upgrades start a backward rebuild when raw history exists. `backfill_day/1` refreshes sessions from events and metric points and moves the boundary in the same transaction. The version check guards the upgrade. Neither `run/1` nor `backfill_day/1` checks the writer version. The lock serializes writers but still permits an older node to write later.

`Rollups.reprice/0` stores the price fingerprint and queues sessions with positive estimated cost or fewer priced requests than requests. A reported cost can keep its total while its token split changes. Include those sessions when changing list prices or split rules. See `lib/geared/activity/prices.ex` and `lib/geared/analytics/context.ex`.

1. Add compatible storage before enabling new writers. Require each writer to match the active definition and price version under the lock.
2. Build new summaries alongside the current version. Track coverage separately for each version and preserve historical rows without raw inputs.
3. Compare old and new reports for identical filters and cutoffs. Check queue age, batch duration, raw fallback volume and report age.
4. Switch readers only after coverage and expected results agree. Keep the previous summaries available for rollback. Invalidate prepared reports on each switch.

## Verification before release

Extend `test/geared/rollups_test.exs` and `test/geared/activity/session_facts_test.exs`. Compare raw results, pending reads, completed batches and backfill. Use independent expected values because both paths share builders.

- Replay a batch and commit another insert during refresh. The later insert must remain queued. A failed refresh must preserve prior rows and pending work.
- Add a late parent link and a late command across midnight. Count one root and attribute the decision to its original hour.
- Check restricted members, mixed-case teams, filtered exports and a local daylight saving transition. Two simultaneous sessions for one person must count overlapping time once.
- Extend `test/geared/retention_test.exs` with a pending boundary hour, an ownership change and a longer retention setting. Historical totals must survive each step.
- Extend `test/geared_web/live/attention_live_test.exs` and `test/geared/annotations/reach_test.exs`. Check cache expiry, permission changes and late evidence that changes the reach decision.
- Run two writer versions against the same queued session in a test environment. Only the active version may publish or advance coverage.
