# Rollups: design

This document describes how Geared keeps the pages fast with the data of a real company. The targets are 500 ms at 30 days and 1.5 s at 90 days. Step 0 (section 3) and the rollup tables (sections 4 to 9) exist. Section 11 has the timings with the rollups. Section 12 adds the day rows and the first links of pull requests. Section 14 has the timings of the flow charts, the attention page and the labels page. Section 16 has the human segments, the old and the new human hours, and their timings. Section 17 has the skills page. Section 18 has the cost charts, and section 19 the per-person numbers. Section 20 has the timings of the team weeks: the change impact, the parallel sessions and the drivers page.

The sections are a log. Each timing names the route of the page at the time of the measure, and later work moved these pages (Nov 29 and 30, 2026). The old routes redirect to the new pages:

| Route in the log | Page today |
|---|---|
| `/usage` | Spend, `/spend` |
| `/people` | Adoption, `/adoption`. The person pages keep `/people/:person` |
| `/outcomes` | Delivery, `/delivery` |
| `/configs`, `/drivers`, `/practices/configurations` | Practices, `/practices` |
| `/skills`, `/mcp` | Toolset, `/toolset` (`?kind=skill`, `?kind=mcp`) |
| `/health` | Data health, `/data-health` |
| `/review` | Home, `/` |

The cost and quality quadrant of `/outcomes` (section 18), the cost flow and slip flow Sankeys (section 14) and the agent fleet of `/people?view=team` (section 19) are no longer in the product. Their timings stay as a record.

On Dec 2, 2026, the configurations page, line survival, the reverted or failed metric, deployments and production went from the product (`docs/vision.md`, Decisions). The timings of these parts, for example `delivery_production` and the configuration groups, stay as a record. `priv/repo/scale_bench.exs`, the script of the timings, also went, because most of its calls named functions that no longer exist. Git history keeps it.

## 1. Measured timings

The data comes from `priv/repo/scale_seeds.exs`: 200 people in 15 teams, 180 days, 119,793 sessions, 13.3 M events, 320,000 metric points, 440,000 payloads, 42,200 pull requests. The database is 8.8 GB. The laptop has 10 cores and 16 GB of memory. PostgreSQL 17 runs with its default server settings (`shared_buffers` 128 MB). The seed puts the tables in time order at the end, as real ingest does.

`priv/repo/scale_bench.exs` times the data loading of each page and of the digest, with the same Analytics calls as the page. "fails" means that one query took longer than the 15 s timeout of the repo, so the page shows an error.

Each cell is "before → after", in seconds. Before is the code of `hooks` at 34220b8 with the default `work_mem` of 4 MB, measured once without a warm-up run, with the 15 s timeout. After is this branch, measured once after a warm-up run, without the timeout. "fails" means that a query passed the 15 s timeout before. An asterisk (*) means that one query still takes longer than 15 s, so the page still fails in the app. The rows of `/delivery`, `/permissions` and `/configs` come from section 10: the median of 3 runs after a warm-up run.

| Page | 7 days | 30 days | 90 days | 180 days |
|---|---|---|---|---|
| `/` (all teams) | 129 → 7.0 | 191 → 31 | fails → 100* | fails → 371* |
| `/` (one team) | 116 → 4.4 | 130 → 8.9 | fails → 18 | 256 → 69 |
| `/people` | 28 → 2.7 | fails → 8.4 | 65 → 26 | fails → 100* |
| `/people/:person` | 256 → 3.9 | 286 → 6.1 | 365 → 9.1 | 386 → 25 |
| `/delivery` | 4.9 → 0.60 | 5.8 → 1.7 | 12 → 11 | 20 → 30 |
| `/outcomes` | 0.64 → 0.38 | 1.7 → 0.74 | 4.7 → 1.8 | 5.4 → 5.5 |
| `/context` | 24 → 2.3 | 42 → 11 | fails → 72* | fails → 358* |
| `/usage` | 24 → 1.6 | 31 → 7.6 | 80 → 27 | fails → 90* |
| `/changes` (28-day windows at 90 and 180 days) | 59 → 3.9 | fails → 13 | fails → 16 | 91 → 14 |
| `/permissions` | 7.3 → 0.01 | 7.2 → 0.07 | 7.5 → 0.21 | 9.3 → 0.41 |
| `/configs` (at most 90 days on the page) | 0.81 → 0.16 | 1.1 → 0.68 | 5.0 → 7.2 | 7.6 → 17 |
| `/sessions/:id` | 0.04 → 0.01 | 0.01 → 0.00 | 0.00 → 0.00 | 0.00 → 0.00 |
| Digest (always 7 days) | 68 → 3.6 | 67 → 3.7 | 71 → 3.9 | 65 → 3.8 |

The targets are 0.5 s at 30 days and 1.5 s at 90 days. After the fixes, only `/permissions` and the session page meet the 30-day and the 90-day targets. Some cells are slower than before. Section 10 explains them.

## 2. Why the pages are slow

A 30-day range has 2.2 M events. The events are wide (470 bytes on average, with two JSONB columns), so a 30-day range is about 1 GB of table.

- A query over the requests of 30 days reads 370,000 rows through the `(kind, time)` index. It takes about 0.4 s.
- A query over all kinds of 30 days, for example the sessions of the range, takes 1 to 3 s.
- The home page runs about 20 queries of these two types: the overview for 6 windows (the range, the previous range and 4 weeks of the leverage map), attention, work types, the mode split, long sessions, the spend flow and the supervision spans.
- Some cards load rows into Elixir: the savings estimates load every request of every session in the range, and the waits load every prompt of the sessions with a turn end.

Indexes and query fixes cannot remove these scans. The pages need values that Geared computes once, when the rows arrive.

## 3. Step 0: session facts, indexes and query fixes (done)

- `session_facts` keeps the agent, the team, the person, the first time and the headless marker of each session. Each insert of raw rows adds the facts of its sessions, built from the raw rows by one query (`Geared.Activity.SessionFacts`). The table only grows, and readers combine the rows of a session by max, min and or, so two ingests never wait for each other. The facts stay after retention.
- New indexes: `events (time)`, `events (kind, session_id, time)`, `events ((data->>'url')) WHERE kind = 'pull_request'`, the team and the person expressions with `time`, `metric_points (time)`, and `events ((data->>'call_id')) WHERE kind = 'tool_result'` with expression statistics.
- Query fixes: the overview reads the owners of only the sessions it needs, the trim findings reuse the overview of the page, the cost by token type and by session age sum in Postgres, the savings queries pass session lists, queries for a session list read from the first time of those sessions, and the permission query finds the tool result of each decision by its call ID.
- `work_mem` is 64 MB for the connections of Geared, and Geared uses unnamed statements, so Postgres plans each query with its parameters.
- Open pages hear about new data at most once in 10 s.

## 4. Precomputed values for each page

| Page or card | Values |
|---|---|
| Overview: spend, idle spend, spend flow, Friction | `session_hours`: cost, root session, commits of the main session |
| Overview: Ratio, attention, digest | `session_spans`: human time; `session_turns`: waits, human prompts |
| Overview: work types, long sessions, mode split | `session_hours`: tool calls by category, first and last time, mode |
| Usage | `session_hours`, `session_hour_models`, `session_hour_tools`. The measures stay on the raw metric points. |
| Context and cost | `session_hour_models` (cost by token type, by thread, by session age), `session_hour_tools` (bytes by tool, skills), `session_savings` |
| People, person | `session_hours` (sessions, agents), `session_turns` (active days from human prompts, agent hours, peaks, waits), `session_hour_decisions` (active days from decisions by hand), `session_spans` (human hours) |
| Delivery, outcomes, configurations | `session_hours`: the sessions of the window and the cost of each session. The pull request tables stay as they are. |
| Permission prompts | `session_hour_decisions`: tool, command, decisions by person and by configuration |
| Session page | none: it reads the rows of one session through the `session_id` index |

## 5. Tables

`Geared.Rollups` owns the tables. Each row belongs to one session and has `session_id`, `root` (the main session of a Codex subagent thread, else the session), `agent`, `team` and `person`.

- `session_hours`: one row for each session and hour. Events and metric points, the first and last time, requests, priced requests, cost, estimated cost, the four token types, API errors, tool calls and failures, calls of edit, shell and web tools, approvals by hand, hook commits, the project, the commit count, the keyboard seconds and the agent seconds from OpenTelemetry, and the mode and the commits of the main session. Codex sends its agent seconds without a session, so they are in no rollup.
- `session_hour_models`: the same key with the model, the thread class (main, subagent, overhead), the subagent type and the session age bucket. Requests, priced requests, cost, the four token types, and the cost of each token type at list price.
- `session_hour_tools`: the same key with the tool and the skill. Calls, failures, OpenTelemetry sizes, hook sizes, whether the session has hook sizes, and `exec_calls`: the MCP rows of a Codex `exec` call, which have no sizes. A Claude Code `skill_activated` event adds a row of the tool `Skill` with 0 calls. A partial index on `hour` covers the `Skill` rows (section 17).
- `session_hour_decisions`: the same key with the tool and the command prefix. Decisions, approved by a person, approved by a rule, rejected by a person and rejected by a rule. A rule is the configuration or a hook.
- `session_turns`: one row for each turn of a main session: the prompt, the end of the turn, the next prompt, the reach of the turn (`human_end`), the facts of its human segments (section 16), and whether the prompt is short. Waits, human segments and prompt counts come from these rows. Each turn also has the features of the turn classes (section 13).
- `session_spans`: the merged human segments (engaged spans) of each interactive main session. The human time of people and teams merges these rows. Before the cap of section 16 they were about 5 times fewer than the turns. On the scale seed they are now about as many as the turns.
- `session_savings`: one row for each session, hour, savings rule and label, with the estimate and the number of entries. The rule `combined` has the estimate without overlap.

`session_facts` got the facts that a session can only gain: `person` (also from hook rows), `root` and `thread_type` of a Codex thread, `acted` (a person answered a prompt by hand, or keyboard time), `hooked`, `committed` and `delivered`. The mode comes from these facts, so `Geared.Analytics.Modes.of/1` reads one table.

Changes to the planned design:

- Other tables for time. `session_intervals`, `session_waits` and the human prompts became `session_turns` (one row for each turn) and `session_spans` (the merged human intervals of each session). Measures stay on the raw metric points: they are few, and Codex sends them without a session.
- The team, the person and the agent of a rollup row are those of its session (the OpenTelemetry team and person when the session has them), not of each raw row. So a hook row without a person counts for the person of its session, on every page. The filters work the same way on all tables.
- A Codex subagent thread is part of its main session on every page: in the session counts, the spend flow, the spend without a commit, the session costs of delivery, outcomes and configurations, the work types and the mode split. The link of a thread is a session fact for all time, not only for one day around the window. This fixes the known gap of the thread work.
- People and the loom count the rows with a kind from all sources, not only OpenTelemetry rows. Rows without a kind are in no rollup. Signal rows (`Geared.Activity.Event.signals/0`, for example a notification or the end of a session) are only in the features of the turns (section 13).
- The hook sizes rule of the context page (`hooked`) is a fact of the session for all time, not for the window.
- The savings estimate of a request comes from its whole session, also the requests after the end of the window. Before, a session ended at the end of the window.
- Pages load their data once on the first visit, when the socket connects. The first HTML shows that the data loads.

## 6. Summary freshness

- One SQL builder for each table (`Geared.Rollups.build/2`) makes the rows from the raw rows that match a filter. The refresh, the backfill and the edges of a window use it. Savings use one Elixir builder (`Geared.Analytics.Savings.rows/2`), because the rules are Elixir.
- Ingest records full rebuilds in `rollup_queue` and changed UTC hours in `rollup_changes`. Both use the same sequence. Each insert adds work in its own transaction.
- The worker selects up to 16 sessions in arrival order. It removes their work in one database snapshot. A later commit stays for the next batch.
- An ordinary insert replaces the affected hours and merges all stored hours of each affected day. A change to session facts also invalidates the summaries of child sessions.
- The worker updates permissions when a decision, request for permission or tool result arrives. It reads savings history once per batch of affected sessions. A new skill list can change earlier estimates.
- The turn builder can resume at the last turn before the first changed hour. It reads two earlier turns for context. It requires stable stop and prompt signals. Separate prompt records, insufficient history or a retention limit require a full calculation of retained turns.
- The worker merges spans from stored turns. Reports combine intervals after applying access and time filters. The first link of a pull request supplies its session. A merge counts once at merge time.
- Permissions, Spend and Context share ranked findings for the same filters and PostgreSQL snapshot. Each page applies its own links. An unrelated write can invalidate the result. The reader checks access again before returning it.
- For an existing session with unchanged facts, pages use the last completed summaries while the worker processes new events. The date bar shows the refresh status. Partial hours can include newer events.
- New sessions and sessions with changed facts use raw data until the worker finishes. A queue entry with no start hour requests a full refresh.
- A refresh does not build rows older than the retention limit again, because their raw rows are gone.
- `test/geared/rollups_test.exs` inserts rows through `Geared.Ingest.ingest/2` and `Geared.Ingest.hook/2`: duplicates, late rows, rows on both sides of an hour edge, a session over the window start, a thread with a late link and a late commit of its main session. For each page function, it compares the results before the job (raw rows), after the job and after a backfill, for windows that start and end inside an hour, with team, person and agent filters. Both sides share the builder, so the other tests check that the builder follows the rules of each page.

### Prepared Attention reports

Each app node prepares the current 30-day and 7-day reports for the whole organization. The process uses the rollup connection pool. It reads each report in one read-only transaction with repeatable read isolation. It replaces the in-memory copy only after the transaction commits.

The process starts at boot and waits five minutes after each pair of reports. The page shows the report time and its data cutoff. The supervision export uses the same reports. A refresh between requests can change the result.

The page calculates the report on request for members, filters, earlier periods, and other date ranges. It also does this when the report is missing, more than 15 minutes old, or covers different local dates. The first request after a restart can take longer.

## 7. Edge hours

A window `[since, until)` reads the stored rows of the whole hours inside it. It builds the rows of `[since, next hour)` and `[last hour, until)` from raw rows through the same builder, with the `time` index.

The hours are UTC. A day in the dashboard time zone is a set of whole hours when the offset of the zone is whole hours. A zone with a 30 or 45 minute offset is not supported: its days and hours of the series would be wrong.

Turns have exact times, so a window cuts them at `since` and `until`, without an edge rule. A prompt counts in the window of its time, and a wait in the window of the prompt that ends it.

Savings estimates use the whole session. A partial hour can use the stored estimate if the range includes all recorded activity in that hour. Otherwise the page calculates the estimate from the full session and filters the requests by time.

## 8. Human time and prompt origin

These rules from `Geared.Analytics.Timing` are in the turn builder. Changes:

- The turns of a session come from all its rows, not only from the rows in the window. A window cuts them. Before, a session over the window start began with its first prompt inside the window, and the prompt source of a session could change with the window.
- The person and team of the human time are those of the session (section 5).
- The merge of intervals runs in SQL (`Timing.union_seconds/2`), for each person, each team and each person and day. Durations are in UTC, so an interval over a change of daylight saving time has its real length.
- The supervision load (agent hours by local day, peaks, human hours, waits, after hours) runs in SQL. The Elixir helpers `peak/1`, `split_at_midnight/2`, `after_hours?/1` and `Timing.load/1` are gone, and a test of `Supervision.load/1` checks their rules.

## 9. Migration and backfill

- The migration adds the tables and the facts columns, and builds the new facts of all sessions. It does not build rollup rows. It sets `rollup_state.backfill_before` to the next hour when raw rows exist.
- The job builds the history in day batches, from now back to the oldest row, between the refreshes of the queue. A batch builds again all sessions with a row in its day, so ingest goes on during the backfill.
- Until the backfill is done, a page reads the hours before `backfill_before` from raw rows, so it is correct but slow for old windows.
- `Geared.Retention.run/1` deletes nothing while the backfill runs, because a rollup row cannot come back after its raw rows are gone.
- The job and the backfill use the same advisory lock. The job selects the batch and removes duplicates in one statement. Concurrent inserts after that snapshot remain in the queue. A failed refresh rolls back the queue changes.
- Each backfill batch also builds the session facts of its sessions again, so facts that an older release wrote during the deploy get the new columns.

Known limits:

- Stop the old workers before you start the new workers. Older workers can remove queue entries without updating the hourly summaries for Alerts and Data Health. The new worker builds these summaries from available history on its first run.
- During a full refresh, pages can omit hours before the raw data retention limit until the worker commits the new summaries.
- The builders, the tool categories, the timing limits and the savings rules are in the stored rows. A change of one of them increases `Geared.Rollups.version/0` in the same commit. On its first tick, the job of the new release compares it with `rollup_state.version`. When the code version is greater, the job sets `backfill_before` to the next hour and stores the version, under the rollup lock (`Geared.Rollups.upgrade/0`). So the new code builds all rows again in the background, and no migration is necessary. Before this version (2026-12-04), a migration set `backfill_before`. The release command runs the migration while the old release still serves, so the old job could build days with the old definitions.
- The price list is in the stored rows too, but a price change needs no step. `Geared.Rollups.reprice/0` compares the fingerprint of the price list with `rollup_state.prices` on each tick of the job. When they differ, it builds again the sessions with an estimated or unpriced request, in one transaction with the new fingerprint (section 21). The split of a reported cost by token type keeps the prices of its build until the session gets new rows.

## 10. Slower cells: causes and fixes

After step 0, three pages were slower: `/configs` (always 90 days), `/delivery` at 90 and 180 days, and `/permissions` at 180 days. EXPLAIN (ANALYZE, BUFFERS) on the scale data showed three causes.

- **Generic plans for list parameters.** Ecto uses named prepared statements. After 5 runs of a statement on a connection, Postgres can change to a generic plan. A generic plan does not know the length of a list parameter and expects about 10 items. For the costs of 59,000 sessions at 90 days, the generic plan read the requests one session at a time through the `(kind, session_id, time)` index: 1.05 M buffers, against 510,000 for the custom plan. For the times of 35,000 commit SHAs, it searched the list for each row without a hash: 29 s, against 0.7 s. In a test with 8 runs on one connection, the commit times query took 0.3 s in runs 2 to 5 and 25 s in runs 6 to 8. With unnamed statements, all 8 runs took 0.3 s. This is why one query took 11 s in one run and 136 s in another in the bench. Fix: `prepare: :unnamed` for `Geared.Repo`, so Postgres plans each query with its parameters. The planning takes 3 to 30 ms for each query.
- **No time bound for a session list.** The session costs, the commits, the pull request links and the merged pull requests of the configurations read every row of their kind since the start of the data, also for a 7-day page. At 90 days, the cost query read 2.2 M requests to use 1.1 M. Fix: `Geared.Analytics.Query.of_sessions/2` adds `time >= min(first_at)` of the sessions, from `session_facts`. No row of a session is older than its `first_at`, so the results do not change. The time is a parameter: with a subquery, the planner did not know the size of the range, and at 180 days it read every event through the time index (865,000 buffers). At 90 days, the cost query now reads 422,000 buffers instead of 510,000, and the commit query reads 35,000 instead of 70,700 (5.3 s to 0.12 s). At 180 days, both read the same buffers as before.
- **Permission commands for every tool call.** The commands query grouped every tool result of the sessions with a decision, 4.5 M rows into 2 M groups, and sorted them on disk (530 MB), to join 73,000 decisions. The list of 53,000 sessions did not help: at 180 days the plan read all tool results. Fix: each decision reads only the tool results with its call ID (a lateral join), through a new index on `data->>'call_id'` for tool results (285 MB). Postgres ignores the statistics of a partial index, so it expected 22,000 rows for one call ID and did not use the index. The migration also adds expression statistics on the call ID and runs `ANALYZE events`.

The configurations page now has the range control of the other pages: 7, 30 and 90 days, 30 days by default.

Timings on the same database, in seconds, median of 3 runs after a warm-up run, without the timeout. Before is `hooks` at 97f75b8, after is this change:

| Page | 7 days | 30 days | 90 days | 180 days |
|---|---|---|---|---|
| `/delivery` | 0.57 → 0.60 | 1.9 → 1.7 | 23 → 11 | 28 → 30 |
| `/permissions` | 0.10 → 0.01 | 0.53 → 0.07 | 7.0 → 0.21 | 17 → 0.41 |
| `/configs` | 0.14 → 0.16 | 0.84 → 0.68 | 13 → 7.2 | 88 → 17 |

The functions `delivery/1`, `permissions/1`, `configs/1` and `outcomes/1` return the same results before and after, for 30, 90 and 180 days, with all teams, one team and one person. Only the last digits of some float sums differ, because Postgres adds the rows in another order.

The code of `/delivery` did not change since 34220b8. The 34220b8 numbers in section 1 come from one run without a warm-up, on a database without the new indexes, so they are not a good base for this page.

Not fixed yet:

- `/delivery` at 180 days ("All time" on this data) takes 30 s, and `/configs` at 90 days takes 7.2 s. The session costs must read every request of the sessions. At 180 days, that is 2.2 M requests in 510,000 buffers (11 s in EXPLAIN). The change from 28 s to 30 s is noise: the plans read the same buffers. The sessions of the delivery page read every event of the range: 5 s at 90 days. Only `session_hours` removes these scans.
- At 90 days, the commit times of `/delivery` take 4.3 s in the bench and 0.3 s alone. The query reads the pages of all 180,000 commits (70,700 buffers). The probable cause, not verified: the old commit query read all these pages just before, and the new one reads only half of them, so the commit times read the other half from disk. The database is 10 GB and the laptop has 16 GB of memory, so all timings vary from run to run.
- `overview.ex`, `attention.ex`, `modes.ex`, `savings.ex` and `people.ex` also read rows for a session list without a time bound. They can use `of_sessions/2`. This change did not edit them, but they get the fix for generic plans.

The rollups (sections 4 to 9) replace the session costs and the sessions of the delivery page with `session_hours`, and the permission decisions with `session_hour_decisions`. Section 11 has the new timings.

## 11. Timings with the rollups

Same database as section 1, after the migration and the backfill, with the rollup job off. Median of 3 runs after a warm-up run, with the 15 s timeout. No cell failed. Before is the "after" column of the table in section 1 (for `/delivery`, `/permissions` and `/configs` the numbers of section 10). These numbers are from before the work on human time and threads, which made the raw queries slower, so the real change is larger. Each cell is "before → after", in seconds.

| Page | 7 days | 30 days | 90 days | 180 days |
|---|---|---|---|---|
| `/` (all teams) | 7.0 → 2.1 | 31 → 3.4 | 100* → 5.6 | 371* → 11 |
| `/` (one team) | 4.4 → 1.6 | 8.9 → 2.0 | 18 → 2.2 | 69 → 2.6 |
| `/people` | 2.7 → 0.56 | 8.4 → 1.2 | 26 → 2.7 | 100* → 4.9 |
| `/people/:person` | 3.9 → 2.3 | 6.1 → 2.8 | 9.1 → 3.0 | 25 → 4.3 |
| `/delivery` | 0.60 → 0.45 | 1.7 → 1.3 | 11 → 4.0 | 30 → 10 |
| `/outcomes` | 0.38 → 0.36 | 0.74 → 0.46 | 1.8 → 1.1 | 5.5 → 2.6 |
| `/context` | 2.3 → 0.33 | 11 → 0.84 | 72* → 2.2 | 358* → 3.3 |
| `/usage` | 1.6 → 0.48 | 7.6 → 1.1 | 27 → 2.7 | 90* → 3.9 |
| `/changes` (28-day windows at 90 and 180 days) | 3.9 → 1.5 | 13 → 2.4 | 16 → 2.4 | 14 → 2.3 |
| `/permissions` | 0.01 → 0.00 | 0.07 → 0.00 | 0.21 → 0.01 | 0.41 → 0.02 |
| `/configs` | 0.16 → 0.05 | 0.68 → 0.37 | 7.2 → 1.6 | 17 → 3.1 |
| `/sessions/:id` | 0.01 → 0.00 | 0.00 → 0.00 | 0.00 → 0.00 | 0.00 → 0.00 |
| Digest (always 7 days) | 3.6 → 1.1 | 3.7 → 1.1 | 3.9 → 1.2 | 3.8 → 1.1 |

A page also loads once now on the first visit, not twice. The table counts one load.

`/outcomes`, `/permissions`, `/configs` and the session page meet the 30-day target. `/outcomes`, `/permissions` and the session page meet the 90-day target. The other pages do not. The causes, from `GEARED_BENCH_QUERIES=1` and EXPLAIN (ANALYZE, BUFFERS):

- **Hour rows.** `session_hours` has 86,600 rows in 30 days, 4.3 hours for each session. One query over them takes 30 to 90 ms at 30 days: the index scan on `hour` takes about 27 ms, and a sort for `count(DISTINCT root)` about 20 ms. The edges take about 4 ms. The home page runs 9 of these queries for each load, `/usage` 8. At 90 days, one query takes 200 to 430 ms.
- **First links of pull requests.** The overview reads the first link of each pull request of a window (`DISTINCT ON` through the URL index), about 80 ms for each window. The home page has 6 windows (the range, the previous range and 4 weeks of the trail), and the person page reads the pull requests of all people. The pull request side has no rollup.
- **Supervision days.** 97,800 turns in 30 days, cut at midnight and swept for each person and day: 380 ms at 30 days, 1.3 s at 90 days.
- **Savings and tools.** `session_savings` has 1.4 M rows and `session_hour_tools` 2.2 M rows. At 90 days, the savings query takes 690 ms and a tools query 400 to 480 ms.
- **Delivery.** At 90 days, the commit times by SHA (raw rows) take 1.5 s, and the pull requests 570 ms.
- **Elixir.** About 0.5 to 1 s of the home page is not in queries: the savings of the edge sessions and the answers.

Next steps that the numbers point to: a table of whole days for each session, which has about 4 times fewer rows than the hours; the first session of each pull request in `pull_requests`; and fewer queries for each page, because several cards read the same hour rows for each session.

Backfill and disk:

- The migration took 13 s on this database, with the new session facts of 13.3 M events.
- The backfill built 179 day batches in 455 s, with ingest off.
- The rollup tables take 1.5 GB after `VACUUM FULL`: `session_hour_tools` 515 MB, `session_hour_models` 381 MB, `session_savings` 308 MB, `session_hours` 201 MB, `session_turns` 134 MB, `session_spans` 24 MB and `session_hour_decisions` 17 MB.

## 12. Day rows and first links

Section 11 named two next steps. Both exist now.

### First link of each pull request

The overview reads the session and the agent of the first link of each pull request of a window. Before, it found them in the link events with `DISTINCT ON` over the URL, about 160 ms for each window. The home page has 6 windows.

- `pull_requests` has 3 new columns: `first_session_id`, `first_agent` and `first_linked_at`. They store the raw session ID. The root session and the team come at read time, as before, because a later link of a Codex thread can change the root.
- `Geared.Outcomes.refresh_first_links/1` finds the earliest `pull_request` event of a list of URLs (by time, then by ID). It changes a stored link only to an earlier one. So a link with an earlier time that arrives later wins, and two refreshes at the same time cannot put back a later link.
- `Geared.Activity.insert/3` calls it in the insert transaction, for the links in the rows. `Geared.Outcomes.upsert/1` calls it after the insert of the pull requests. So the link and the GitHub sync can come in any order. The upsert replaces only the keys of `pull_request_attrs/4`, so a sync does not clear the new columns.
- The migration fills the columns from the link events. Retention keeps the `pull_request` events, so a refresh is always correct.

The code has two definitions of a link between a session and a pull request:

- The first link: the earliest link of a pull request, from all sessions. Only the overview (`linked_prs` in `Geared.Analytics.Overview`) uses it. This site now reads the new columns.
- Any link: a pull request counts when one of its links matches the window or the filters. The outcomes page (`outcomes/1`, `baseline/1`), the survival of the changes page, the person page (`pull_requests/1`, `loom/1`), delivery, configurations, the long sessions finding, the spend flow, `mark_authors/0` and the deployments use it. These sites did not change. The moduledoc of `Geared.Analytics.Outcomes` says that a pull request counts when its first link is in the window, but the code counts a pull request with any link in the window.

Known limits:

- If a link and the first sync of its pull request commit at the same moment, each refresh can miss the row of the other. The columns then stay empty until the next link of that pull request, or the next sync of it while it is open.
- During a rolling deploy, nodes of the older release do not refresh first links and do not write day rows. After such a deploy, set `backfill_before` to the current hour (section 9), and run `Geared.Outcomes.refresh_first_links/1` for the pull requests of the deploy time.

### Day rows

- `session_days` has the key of `session_hours` with a UTC `day` in place of the hour. UTC days are necessary because `GEARED_TIMEZONE` is runtime configuration. The scale data has 119,793 day rows and 529,834 hour rows, 4.4 times fewer. The table takes 40 MB.
- A day row merges the hour rows of its session and day: the first time by min, the last time and the project by max, all other values by sum. The mode and the commit and delivery facts of the session are in the key, so hour rows with other facts stay apart.
- `Geared.Rollups.refresh/1` writes the day rows from the stored hour rows, after it writes the hour rows. So the job, the backfill and the rebuild of a Codex thread write them. The day of the retention limit gets its day rows again from all its hour rows, also the older hours. The migration fills the table from `session_hours` with one `INSERT ... SELECT ... GROUP BY`, so a second backfill is not necessary.
- `Geared.Rollups.all/5` reads a `session_hours` window in three parts: the whole UTC days from `session_days`, the whole hours of the partial days at both ends from `session_hours`, and the parts outside whole hours from raw rows, as before. The queued sessions come only from raw rows, so the day rows exclude them as the hour rows do. Without a whole day in the window, the day part is empty.
- These rows have no `hour` column, so a query that needs the hour fails and does not give wrong numbers. The 4 queries that group by hour or by local day pass `hours: true`: `series/2`, the active days and the weekly people of `people/1`, and the edge sessions of `Savings.estimates/1`.
- Each row has the session columns, so `count(DISTINCT root)` and the other distinct counts stay correct over the three parts.
- The builder of the raw edges found the facts of the main sessions with a hash join over all of `session_facts` (about 30 ms for each query), because the planner expected too many sessions. It now passes the sessions as an array, and Postgres uses the index. The rows do not change.

### Timings

Same database, after both migrations, with the rollup job off. Median of 3 runs after a warm-up run, with the 15 s timeout. Each window ends now, after the last row of the data. Each cell is "before → first links → day rows", in seconds. Before is `hooks` at 37c2f7e, measured again for this change, because the numbers of section 11 are from before the work on human time and threads.

| Page | 7 days | 30 days | 90 days | 180 days |
|---|---|---|---|---|
| `/` (all teams) | 1.7 → 0.88 → 0.79 | 3.2 → 2.6 → 1.8 | 6.3 → 5.5 → 3.6 | 11 → 11 → 8.7 |
| `/` (one team) | 1.3 → 0.53 → 0.47 | 1.8 → 1.2 → 0.72 | 2.1 → 1.3 → 1.1 | 4.0 → 1.6 → 1.6 |
| `/people` | 0.42 → 0.43 → 0.26 | 1.3 → 1.1 → 0.86 | 2.8 → 2.6 → 2.5 | 4.9 → 4.8 → 4.5 |
| `/people/:person` | 1.7 → 0.99 → 0.91 | 2.4 → 2.0 → 1.3 | 2.6 → 2.2 → 1.6 | 5.4 → 2.3 → 2.1 |
| `/delivery` | 0.46 → 0.41 → 0.44 | 1.3 → 1.3 → 1.1 | 4.6 → 4.5 → 4.4 | 14 → 12 → 12 |
| `/outcomes` | 0.38 → 0.49 → 0.42 | 0.55 → 0.68 → 0.61 | 1.3 → 1.4 → 1.2 | 2.9 → 3.5 → 2.9 |
| `/context` | 0.22 → 0.21 → 0.18 | 0.79 → 0.76 → 0.74 | 2.2 → 2.2 → 2.3 | 3.3 → 3.4 → 3.3 |
| `/usage` | 0.26 → 0.25 → 0.19 | 0.96 → 0.96 → 0.65 | 2.6 → 2.6 → 1.6 | 4.2 → 4.1 → 3.0 |
| Digest (always 7 days) | 0.94 → 0.41 → 0.39 | 0.92 → 0.40 → 0.35 | 0.93 → 0.40 → 0.33 | 0.93 → 0.41 → 0.32 |

From `GEARED_BENCH_QUERIES=1`:

- First links: the home page at 30 days ran the `DISTINCT ON` query 7 to 8 times for each load, about 1.3 s in total. After the change, this query does not run.
- Day rows: one hour-row query of the home page took 61 ms on average at 30 days and 238 ms at 90 days. One day-path query takes 35 ms and 74 ms. On `/usage` at 90 days, one query went from 225 ms to about 50 ms. The hour-row queries of the home page took about 590 ms for each load at 30 days, and now take about 270 ms.
- The pages changed less than the queries, because other queries now take most of the time (see below). At 30 days, a day-path query still reads about 19,500 day rows, sorts them for `count(DISTINCT root)` and is planned again (3.5 ms). The edges take about 5 ms.
- The small changes in the other cells, for example `/outcomes` and `/delivery` at 7 days, are noise. Their code did not change.

### Equivalence

A script ran the functions of the home page, `/people`, `/people/:person`, `/delivery`, `/outcomes`, `/context`, `/usage` and the digest for 7, 30, 90 and 180 days, for all teams, one team and one person: 81 results for each run. Each window has a fixed end inside the data. The script compared the results of the new code with the results of 37c2f7e, after it sorted the lists and rounded the floats to 6 digits. The runs:

- UTC, with the end at 14:27:31.123456 UTC, so both edges are inside an hour.
- `GEARED_TIMEZONE=America/Sao_Paulo`, with the same end.
- UTC, with the end at UTC midnight, so the window has no edges and no partial days.
- `GEARED_TIMEZONE=America/Sao_Paulo`, with the end at local midnight (03:00 UTC), so the window does not start at UTC midnight.
- 400 sessions of the last 8 days in `rollup_queue`, with the first and the fourth window. The base is the run without a queue.

After each change, all results are equal, with one exception. `recent_sessions` of `/usage` sorts by `max(last)` with `LIMIT 20`, and many sessions of the scale data have the same last time. So the 20 sessions can change between runs and plans. The list of their last times is equal in all runs, and the code of 37c2f7e gives the same difference with a queue.

The scale data has no session over a UTC midnight. A DataCase test in `test/geared/rollups_test.exs` covers this case. It has sessions over two UTC midnights, windows with partial days at both ends, a window of whole days, and team, person and agent filters. It compares the pages before the job (raw rows), after the job, and with a late row that puts one session in the queue. Without the queue exclusion of the day rows, this test fails. On the scale data, `Rollups.refresh/1` for 500 sessions wrote the same day rows as the migration.

### Still slow

- `/people` at 90 days (2.5 s): the turns queries of the supervision days take about 1.6 s for each load, and the active days and the weekly people still read hour rows (about 300 ms each).
- The home page at 90 and 180 days: the savings query (`session_savings`, 1.2 s at 180 days), the spend flow, which reads the link events of all sessions of the window (0.5 to 2 s at 180 days), the full pull request rows of the Slip baseline (up to 2 s at 180 days) and the turns.
- `/context` at 90 days (2.3 s): the queries over `session_hour_models`, `session_hour_tools` and `session_savings`, 300 to 500 ms each. These tables have no day rows.
- `/delivery` at 90 and 180 days: the commit times by SHA, the pull request rows and `delivery_production` by SHA (each 1 to 1.7 s at 180 days), and the costs of all sessions of the window.
- `/usage` at 90 days: `series/2` by week and the tool and model queries read hour rows (300 to 440 ms each).

## 13. Turn features

`session_turns` has the features that `Geared.Analytics.TurnClasses` reads. The turn builder writes them, so the job, the backfill and the read path of queued and unbuilt sessions give the same values. A feature is NULL when the rows do not say. The builder never puts a default in its place.

- The prompt: the origin, the permission mode, the own length, the paste ratio, the estimate flag, the structure flags and the acknowledgement of the hook prompt, and the slash command of the OpenTelemetry prompt with the same prompt ID. Codex hook prompts have no prompt ID, so their turns start at the OpenTelemetry prompt. A hook prompt less than 2 s before the next human prompt belongs to that prompt, because hook times have whole seconds.
- Inside the turn: approvals and rejections by hand, plan approvals and plan rejections (`ExitPlanMode`), interrupts, permission waits (`PermissionRequest`, and the Gemini CLI `ToolPermission` notification) and prompts that an agent started.
- The end: `interrupted`, `completed` or NULL, the question flag and the crons of the last turn end.
- The turn before: its end, its question flag, whether it had a rejection, whether it left plan mode, whether it had a cron, and the gap in seconds to this prompt.

The turn builder now reads the signal rows. A signal row is in the turn of its time, but it does not move the end of a turn, so the turn times stay as before. An interrupt row sorts before a prompt of the same second, as a turn end does.

The migration adds the columns and sets `backfill_before` to the next hour (section 9). Until the backfill is done, the pages read the older turns from raw rows.

Measured on the scale data (old builder and new builder, same database):

- One backfill day (2026-11-20, 4,297 turns): 4.2 to 5.1 s with the old builder, 3.5 s with the new builder. The two builders give the same timing columns for all 4,297 turns (`EXCEPT ALL` in both directions is empty).
- The class mix of the people page over the stored turns (330,022 turns in 100 days): 140 ms at 30 days and 390 ms at 90 days. The scale data has no prompt features, so it has few feature groups. Real data has more groups, but the cost of the query comes mostly from the number of turns.


## 14. Flow charts, attention and labels

The cost flow, the slip flow, the attention page and the labels page read the rollups. The scale data is a copy of `geared_scale` with all migrations (`geared_scale_phasec`). It has 97,220 turns in 30 days and 292,803 turns in 90 days, and no prompt features, so all turns are unclassified. Each window ends now. Median of 3 runs after a warm-up run, from `priv/repo/scale_bench.exs` and from single calls of each function. The laptop had a load average of 5 to 7 from other work during the runs, so the numbers vary by about 20%.

| Work | 30 days | 90 days |
|---|---|---|
| `CostFlow.rows/1` and `CostFlow.team_rows/2` (on `/`) | 0.25 s | 0.60 s |
| `/` (all teams, all cards) | 2.3 s | 9.1 s |
| `outcomes/1` alone | 0.43 s | 1.4 s |
| `outcomes/1` and `SlipFlow.flows/1` | 0.55 to 0.78 s | 1.5 to 1.6 s |
| `/outcomes` | 0.78 s | 1.9 s |
| `AttentionFlow.flow/1` | 0.75 s | 3.1 s |
| `/attention` (`overview/1` and the flow) | 0.99 s | 3.5 s |
| `/labels` (no labels in the data) | 0.09 s | 0.08 s |

Notes:

- `/` at 90 days takes 9.1 s on this database and under this load, against 3.6 s in section 12. No run of `main` on this database gives a base, so this number is not a change from this branch. The cost flow is 0.6 s of it. The slowest queries are the hour rows of the other cards (3.5 s for 16 queries), the pull request rows of the Slip baseline (2.1 s), the savings (0.8 s) and the tools (0.6 s). This change did not change these queries.
- The attention flow needs every interactive turn of the window, because the priority rule compares the turns of one person in time. The first version swept the time in SQL with 16 running sums: 2.4 s at 30 days and 9 s at 90 days. The sums were `numeric`, because Postgres sums a `bigint` as `numeric`. Casts to `int` made it 1.4 s at 30 days.
- The flow now reads the turns in one scan. One query gives the distinct feature tuples (as JSON, with a 64-bit hash as the key), the autonomous seconds and the approvals, and one row for each session with the arrays of its turn times. Elixir classifies each tuple once and sweeps the time of each person. One row for each session, not for each turn, cut the transfer time: the turns query takes 0.32 s at 30 days and 1.0 s at 90 days. The sweep takes about 0.16 s at 30 days and 0.6 s at 90 days.
- The deliveries of the sessions read the link events from the first time of the sessions on (as `Query.of_sessions/2` does): 0.12 s at 30 days, before 0.26 s without the time bound.
- The attention page does not meet the targets of 0.5 s at 30 days and 1.5 s at 90 days. The next step is a rollup of the human segments of each person, with the rank of each wait from the class of the next prompt. Classes come from the rules at read time, so such a rollup must store the feature key, not the class.

## 15. Minimum group and Slip baseline on the home page

Note: Geared no longer has a minimum group of people. `Geared.Analytics.Privacy` is gone, so the privacy queries in this section and in sections 17 and 18 no longer run. The measurements below are from the time before this change.

On `geared_scale_phasec`, `/` took 3.7 s at 30 days and 11 s at 90 days on `main` (68cbaaf). The 1.8 s of section 12 is from `geared_scale`, so it is not a base for this database. The laptop had a load average of 5 to 7 from other work during all runs, so a cell can change by 30% or more between runs. The query counts below do not depend on the load.

### Causes

From `GEARED_BENCH_QUERIES=1` and EXPLAIN (ANALYZE, BUFFERS):

- **The minimum group read the deliveries again.** `Privacy.team_people/1` and `Privacy.withheld?/1` each ran the merged pull requests, the direct pushes, the resolved pull requests, the session teams and one `session_hours` query. The overview called both for each window. The leverage map called `team_people/1` for each of its 4 weeks, and the cost flow called it one more time. At 30 days, one load of `/` ran the pull request query 26 times and the session teams query 15 times.
- **The Slip baseline read all link events.** `Outcomes.baseline/1` found the links of the pull requests of the window in all 39,486 link events, 30,515 blocks of `events`. With the blocks in memory, the query takes 0.2 to 0.45 s. Without them, it takes 4 to 5 s. In the bench, the other queries of the page push these blocks out of memory, so the baseline took 0.76 s at 30 days and 2.3 to 4.3 s at 90 days.

### Fixes

- The overview reads the people of each team and agent one time for each window (`Privacy.cells/2`). It reads the deliveries for all agents and applies the agent filter in Elixir, so the cells get the delivery teams without more queries. A breakdown by team reads only the people of the teams in its rows, so `team_people/1` reads one `session_hours` query and no delivery query. The leverage map, the cost flow and the cost by team use it. `withheld?/1` on the other pages still reads the delivery teams.
- The Slip baseline reads the link events from the first link of the pull requests of the window on (`min(first_linked_at)`, as a parameter). No link of a pull request is older than its first link, because `Outcomes.refresh_first_links/1` only moves the stored link to an earlier one. At 30 days, the link events need 5,414 heap blocks instead of 30,318. In the profile with warm data, the baseline takes 0.13 to 0.18 s at 30 days (before 0.76 s) and 0.53 to 0.56 s at 90 days (before 2.3 to 4.3 s).

Queries for each load of `/`, from one run of each side after a warm-up run:

| Query | 30 days, main → new | 90 days, main → new |
|---|---|---|
| Pull requests of the window | 26 → 8 | 20 → 6 |
| Session teams | 15 → 6 | 12 → 5 |
| Direct pushes | 15 → 6 | 12 → 5 |
| People of the teams (`session_hours`) | 9 → 7 | 7 → 6 |
| Time of these 4 queries | 1.0 s → 0.43 s | 1.8 s → 0.68 s |

### Timings

Median of 3 runs after a warm-up run, with the 15 s timeout, from `priv/repo/scale_bench.exs`. The two sides ran one after the other, two times. Each cell is "main → new" for round 1 and round 2.

| Page | 30 days | 90 days |
|---|---|---|
| `/` | 7.0 → 2.3, 3.1 → 2.9 | 12.1 → 8.2, 12.9 → 9.6 |
| `/people` | 1.5 → 1.5, 1.5 → 1.8 | 5.3 → 5.7, 5.9 → 5.2 |
| `/usage` | 1.6 → 1.2, 1.4 → 1.2 | 4.4 → 2.7, 4.4 → 3.3 |

- Round 1 of `main` at 30 days had a cold Slip baseline: its two queries took 9.3 s in 3 runs, with one query of 5.4 s.
- `/people` did not change. Its time is the turns of the supervision days, as in section 12.
- In single calls with warm data, `/` takes 2.2 s at 30 days and 6.4 s at 90 days, against 3.1 s and 9.9 s on `main`.
- The functions of `/`, `/people` and `/usage` give the same results before and after. A script compared `period/1`, `report_data/2`, `summary/1`, `people/1`, `supervision_teams/2`, `leverage_trail/1`, `withheld?/1` and `CostFlow.team_rows/2`. It used all teams, one team, one agent, and one team with one agent, for 7, 30 and 90 days, with the end at 2026-11-25 14:27:31.123456 UTC. It ran with a minimum group of 5, 14 and 300 people: with 14, the teams of 13 people make an "Other teams" row, and with 300, every total is hidden. All results are equal, except the last digit of one float sum (`agent_seconds` at 90 days), which also changes between two runs of the same code.

The bench changed in three places. The query table is a `duplicate_bag`: a `bag` kept one copy of each equal `{ms, sql}` pair, so the counts of fast repeated queries were too low. `/usage` calls `Privacy.withheld?/1`, as the LiveView does. `/people` calls `supervision_teams/2`.

### Still slow

`/` does not meet 1.8 s at 30 days or 5 s at 90 days on this laptop. The slowest single query in the two runs took 2.9 s, so the 15 s timeout holds.

- The findings take 2 to 2.5 s at 90 days: the savings and the tools read hour rows, because these tables have no day rows.
- The other `session_hours` queries of the home page take about 3 s at 90 days, with single queries of up to 2.9 s when their blocks are not in memory.
- The privacy queries that remain read the people of each window: 7 queries at 30 days, 0.13 s for each load. An admin, a lead and an install without people see all numbers, so the page could skip them for these viewers.


## 16. Human segments

`reports/Human hours taxonomy for coding agents.md` changes what a human hour means. The rules are in `Geared.Analytics.Timing` and in the README ("Human hours"). This section describes the storage, the old and the new numbers, and the timings.

### Storage

- `session_turns` has 5 new columns: `agent_started`, `first_action`, `last_action`, `answer_at` and `idle_prompt`. They have no threshold, so `Timing.segments/2` can apply any threshold at read time.
- `human_end` is now the reach of a turn: the last time that it can give human time at the largest threshold of the band (30 minutes). Pages select the turns of a window with it, as before.
- `session_spans` merges the segments of `Timing.segments/2` at 15 minutes. `AttentionFlow` reads the same SQL (`Timing.running_end/1`, `Timing.wait_end/1`), so stage 1 of the flow equals `Timing.human_seconds/1` by construction. A test checks this equality for raw and stored rows, and also against `Timing.band/2` at 15 minutes.
- The migration sets `backfill_before` (section 9), so the job builds all rollup rows again. The backfill took 2 s for the demo copy (28 days) and 737 s for the scale copy (179 days).
- The thresholds of the band (5, 15 and 30 minutes) apply at read time. Only `session_spans` and the reach in `human_end` hold the threshold. A change of the default threshold or of the band needs a rebuild (section 9).
- The band at 30 minutes reads the turns whose reach touches the window. A wait of 15 to 30 minutes that starts before the window start and ends inside it is not read. This edge error is at most one wait for each session and window.

### Lead-ins, tried and dropped (2026-12-02)

For one day, human time also counted the 15 minutes before each prompt and before the session end (+9.7% on the demo copy). The rule was dropped as too generous and harder to explain: the wait rule stays. The migration `20261202194537_rebuild_human_waits` builds all rollup rows again. Two parts stay from that change:

- The session timeline has a Human time lane: the union of Agent running and the counted waits.
- A refresh cuts the stored spans at the retention limit. Before, a span from an earlier build that crossed the limit stayed whole and overlapped its new part, and the readers that sum spans counted the overlap twice.

### Old and new numbers

The demo copy is a copy of `geared_demo` (`geared_demo_hh`). The scale copy is a copy of `geared_scale_phasec` (`geared_scale_hh`). Each window ends at 2026-11-26 00:00 UTC. "Old" is `main` at 68cbaaf before the migration. "New" is this branch after the backfill.

| Data and window | Human hours | Leverage | Agent running (old: Watching) | Other | Steering, Relaying |
|---|---|---|---|---|---|
| Demo, 7 days | 210.21 → 192.34 (−8.5%) | 0.1332 → 0.1456 | 169.76 → 151.90 | 40.45 → 40.45 | 0 → 0 |
| Demo, 30 days | 855.25 → 780.12 (−8.8%) | 0.1204 → 0.1320 | 701.02 → 625.88 | 154.24 → 154.24 | 0 → 0 |
| Scale, 30 days | 28,456.58 → 22,753.18 (−20.0%) | 0.1982 → 0.2479 | 21,952.47 → 16,249.07 | 6,504.11 → 6,504.11 | 0 → 0 |
| Scale, 90 days | 82,422.90 → 65,962.25 (−20.0%) | 0.2034 → 0.2542 | 63,461.07 → 47,000.43 | 18,961.83 → 18,961.83 | 0 → 0 |

New values that did not exist before:

| Data and window | Band at 5 / 15 / 30 minutes (h) | Agent running without the cap (h) |
|---|---|---|
| Demo, 7 days | 90.84 / 192.34 / 212.92 | 169.76 |
| Demo, 30 days | 362.09 / 780.12 / 863.34 | 701.02 |
| Scale, 30 days | 9,079.98 / 22,753.18 / 27,985.90 | 21,952.47 |
| Scale, 90 days | 26,381.54 / 65,962.25 / 81,048.76 | 63,461.07 |

Causes:

- **The cap on Agent running is the only cause of the differences.** In the demo copy, 2,289 of 3,514 interactive turns are longer than 15 minutes, and only 9 turns have a human action after the prompt. In the scale copy, 97.4% of the turns are longer than 15 minutes: `scale_seeds.exs` puts a Stop about every 30 minutes and the next prompt 20 s to 10 min later, with no other human action. So nearly every turn loses all its time after minute 15.
- Agent running without the cap equals the old Watching to 0.01 h in every window. So the cap explains the full difference, and no other rule moved time.
- Other did not change. The copies have no `session_end` rows (change 8), no prompt with an agent origin and no session cron (agent-started waits), and no `idle_prompt` notification. All turns are unclassified, so a wait at the end of the window (change 3) stays in Other. The tests cover these cases.
- Deliveries did not change, so Leverage rises by the inverse of the human hours: +9.6% for the demo copy and +25% for the scale copy.
- The session and outcome columns of the flow fall in proportion. The relay bands did not change, because they count turns, not hours.
- The share of counted waits with `idle_prompt` does not show on either copy, because no session has Claude Code hooks with notifications.

### Timings

The cap splits each long turn into an Agent running segment and a wait segment that no longer touch. So `session_spans` has more rows: 101,955 before and 586,251 after on the scale copy, about one span for each turn. Each read of the human time sorts 5.7 times more rows. The seed is the cause: `scale_seeds.exs` makes turns of about 30 minutes with no human action inside them, so 97.4% of its turns pass the cap. Real turns are rarely longer than 15 minutes without input, so real data will see a much smaller effect. The seed stays as it is.

Changes to keep the pages fast:

- `Timing.union_seconds/2` sums the union with one sort and one window: each interval adds only its part after the latest end before it.
- The human time sorts by a 64-bit hash of the person instead of the text.
- The union of a person in one team is also their part of the total, so only the people of two or more teams need a second union.
- `/` reads the human time of all its windows in one query (`Timing.human_seconds_windows/2`): the period, the previous period and the 4 weeks of the leverage map. `Analytics.period/1` passes the result to the overview of each window and to the leverage map. The spans queries of `/` went from 6 to 1 at 30 days and from 5 to 1 at 90 days. No window was read twice before, so the gain comes from one scan and one sort of the pieces.
- `AttentionFlow` reads 6 arrays for each session, as before, and computes the band and the upper bound in three parallel queries while the turns load. The sweep runs in parallel for each person. `/attention` loads the flow and the overview at the same time. So one load of `/attention` holds up to 5 connections of the pool at the same time: the overview, the turns and the 3 band queries. The pool has 10 connections by default.

Paired runs on the same laptop: `main` at dbf8e82 on `geared_scale_phasec`, then this branch on `geared_scale_hh`, alternately, the median of 5 runs after a warm-up run for each cell, in milliseconds. The load average was 5 to 11 from other work, so single cells vary by up to 50%. The table gives the median of the rounds. The branch cells come from bf91d39 before `human_seconds/1` got the `people` key. With the `people` key, the spans query of `/` took 528 ms at 30 days and 702 ms at 90 days, against about 530 ms and 610 ms before it.

| Work | main, 30 d | branch, 30 d | main, 90 d | branch, 90 d |
|---|---|---|---|---|
| `/` | 2,337 | 2,823 (+21%) | 6,576 | 7,289 (+11%) |
| `/attention` (page load) | 1,015 | 1,060 (+4%) | 3,704 | 3,572 (−4%) |
| `AttentionFlow.flow/1` | 734 | 701 (−4%) | 2,623 | 2,761 (+5%) |
| Supervision (`/people`) | 584 | 625 (+7%) | 1,810 | 1,944 (+7%) |
| `/people/:person` | 1,295 | 1,440 (+11%) | 2,071 | 1,962 (−5%) |

`/` is still more than 10% slower than `main` at 30 days on this seed. The spans query of `/` takes about 530 ms against about 160 ms for the 6 queries of `main`. The next step is a rollup of the human segments of each person (section 14 defers it). It is not built, because real data has few turns that pass the cap.

## 17. Skills page

The skills page (`/skills`, `Geared.Analytics.Skills`) reads these rows:

- The installed skills of the window from `session_skills`, joined with the session facts. The rows of each person collapse to their distinct lists before the lists open.
- The skill runs of the last 13 weeks from the `Skill` rows of `session_hour_tools` and the slash commands of `session_turns`.
- The active people of each week of the last 13 weeks from `session_hours`.
- For the impact, the interactive Claude Code sessions of the window from `session_hours` and `session_spans`, and the deliveries of the window.

### Storage of the installed skills

At first, the skill list of a session start was in the `data` of its `session_config` event. On the scale data, the `session_config` rows of 13 weeks are 22,000 heap blocks apart in the events table, because each row sits between the other events of its time. A copy of the same rows in a narrow table, in time order, was 6,900 blocks. With a synthetic list of 20 skills for each session start, `EXPLAIN (ANALYZE, BUFFERS)` gave:

| Query of the installed skills, 13 weeks | Time |
|---|---|
| From the `session_config` events | 3.7 s |
| From a narrow table, lists grouped as `jsonb` | 1.5 s |
| From a narrow table, rows grouped by a hash of the list, then the distinct lists opened | 0.73 s |

So `session_skills` keeps one row for each session and list, with a 16-character hash of the list (`list`). The query groups the sessions by team, person and `list`, and opens only the distinct lists. The 0.73 s ran in `psql` with `work_mem` of 4 MB. Geared uses 64 MB.

### Partial index on the Skill rows

The `Skill` rows are 28,699 of the 1,106,005 rows of `session_hour_tools` in 90 days. The same query over a table of only these rows took 28 to 61 ms, against 288 to 879 ms over all rows. The migration `add_skill_tool_index` adds a partial index on `hour` for `tool = 'Skill'`. On the demo data, `EXPLAIN` with `enable_seqscan = off` shows that the predicate of the page reaches the stored rows and uses the index.

### Timings

The scale data has no skill lists, because `scale_seeds.exs` sends the hash form. `geared_scale_hh` is shared and read only, so the bench did not migrate it. The script `skills_shadow_bench.exs` (not in the repository) used one connection and these TEMP tables, which shadow the tables of the same name for that connection only:

- `session_skills`: a synthetic list for each of the 66,504 session starts of the last 100 days, 200 distinct lists, with 6 project skills of the team and about 13 of 40 personal skills for each person.
- `session_hour_tools`: only the `Skill` rows, in place of the partial index.

Median of 3 runs after a warm-up run, all teams, as a lead (every person row). Other agents used the same database server during the runs, so the timings vary by up to 50%.

| | 30 days | 90 days |
|---|---|---|
| `/skills`, events storage, no partial index (`geared_scale_phasec`) | 4.2 s | 6.5 s |
| `/skills`, `session_skills`, no partial index (`geared_scale_hh`) | 3.8 s | 4.0 s |
| `/skills`, `session_skills` and the stand-in for the partial index (`geared_scale_hh`) | 1.8 s | 3.0 s |
| `/context` on `main`, two runs (`geared_scale_hh`) | 2.3 s, 1.9 s | 6.5 s, 5.9 s |
| `/context` on this branch (`geared_scale_hh`) | 2.0 s | 7.2 s |

The change of the tool rows adds the `skill` events to the rows that the builder reads. The scale data has no `skill` events, so `/context` reads the same rows, and its differences are noise.

### Still slow

`/skills` does not meet 0.5 s at 30 days or 1.5 s at 90 days. In the last row, the database time was 1.4 to 1.6 s at 30 days and 2.2 to 2.8 s at 90 days:

- The installed skills: 0.3 to 0.7 s. Most of it is the merge of the session facts of about 50,000 sessions.
- The minimum group of the window (`Privacy.withheld?/1` and `Privacy.team_people/1`): 0.3 to 0.5 s, as on the other pages.
- The active people of each of the 13 weeks and the slash commands of 13 weeks: 0.2 to 0.4 s each. They read 13 weeks at every range.
- The impact at 90 days: the sessions, the spans and the deliveries of the window, and the comparison of each skill in Elixir.

## 18. Cost charts

The spend waterfall (`/`), the cost and quality quadrant (`/outcomes`), the budget burn-up and the activity calendar (`/usage`) add no rollup table. The data is `geared_scale_hh` (all migrations, the human segments of section 16). Each window ends now. Other agents loaded the laptop during the runs, with a load average of 7 to 17, so the numbers vary by 20% or more from run to run.

What each page reads:

- `/`: the waterfall is a pure function of the rows of `CostFlow.rows/1`, which the cost flow already reads. No new query.
- `/outcomes`: the quadrant with one dot for each agent or repository is a pure function of the rows of `outcomes/1` and `SlipFlow.flows/1`, which the page already reads. Only a click on "Model" runs one more query (`CostQuality.main_models/2`, over `session_hour_models`).
- `/usage`: the burn-up and the calendar load with `assign_async`, after the other cards, and at the same time as each other. The burn-up reads `Privacy.withheld?/1` for the month and the spend of each local day from 14 days before the month start (`session_hours` with `hours: true`). The calendar runs two queries at the same time: the agent time over `session_hours` with `hours: true`, and the human steering time over the wait segments of `session_turns` (`Timing.segments/2` and `Timing.union_seconds/2`).

The added Elixir work of the first load, median of 20 calls:

| Work | 30 days | 90 days |
|---|---|---|
| `CostFlow.waterfall/2` (about 290 rows) | 0.08 ms | 0.13 ms |
| `CostQuality.quadrant/4`, agents (6,401 and 19,387 pull requests) | 0.7 ms | 7.1 ms |
| `CostQuality.quadrant/4`, repositories | 2.4 ms | 9.6 ms |

So the first load of `/` and `/outcomes` gets at most 10 ms slower, less than 1%. The first load of `/usage` runs the same queries as before, so the cards that were there show as fast as before.

Base and branch in one run, alternating, in ms. The median comes first, then the fastest run:

| Page | 30 days, base | 30 days, branch | 90 days, base | 90 days, branch |
|---|---|---|---|---|
| `/` (5 runs) | 4,971 (4,524) | 5,066 (4,643) | 15,899 (12,836) | 19,971 (11,375) |
| `/outcomes` (9 runs) | 2,736 (642) | 2,262 (852) | 2,039 (1,780) | 1,966 (1,828) |
| `/usage` until the new cards show (5 runs) | 2,263 (1,704) | 3,356 (2,508) | 5,186 (4,332) | 8,323 (6,426) |

The `/` and `/outcomes` cells are noise: the branch adds less than 10 ms of Elixir and no query. At 30 days, `/outcomes` had runs of 10 to 20 s in both columns from the load of other agents. The `/usage` row is real: the two new cards show about 1.1 s after the other cards at 30 days, and about 3 s after them at 90 days.

The new cards alone, from `priv/repo/scale_bench.exs`, median of 3 runs after a warm-up run:

| Work | 30 days | 90 days |
|---|---|---|
| Burn-up card (always the current month) | 395 ms | 369 ms |
| Calendar card | 758 to 987 ms | 2,307 to 2,658 ms |
| `/outcomes` with one dot for each model | 2,558 ms | 11,713 ms |

The model row is the whole `/outcomes` load plus `main_models/2`, in a run at a high load. Alone, `main_models/2` took 87 ms at 30 days and 340 ms at 90 days on `geared_scale_phasec`, before the rebase onto the human segments.

In the calendar card, the human steering query takes 340 to 450 ms at 30 days and 1.8 to 2.6 s at 90 days. The agent time query takes about 300 ms and 760 ms. A first version read the engaged spans of `session_spans` for the human layer: 230 ms at 30 days and 580 to 870 ms at 90 days. The spans also have the time while the agent runs, which the agent layer already shows, so the layer now reads only the waits. A rollup of the waits by person and hour would make the card faster. It is not built, because the card does not hold up the page.


## 19. Per-person numbers on the people pages

The people page shows Leverage, Cost and Slip for each person, with the change from the previous period. The person page shows the three numbers for each of the last 8 weeks and the agent profile. The team view of the people page shows the agent fleet.

Since Dec 1, 2026, the person page has no 8-week trend, no agent profile and no agent work by week. `People.trend/2`, `Geared.Analytics.Profile` and `Supervision.trend/2` are gone, so the notes below about them are history.

### Queries

- `Overview.by_person/2` reads all people at once, with one query for each metric: the merged pull requests, the direct pushes, the resolved pull requests, the session teams, the modes, the spend by person and the sessions by person. It runs for the window and for the previous window, at the same time.
- The human time of the two windows comes from one read of the spans (`Timing.human_seconds_windows/2`). The supervision load of the page takes the same result, so the page reads the spans one time. Before, the supervision load read them on its own.
- The page runs the per-person numbers next to its other calls, so the page waits for the slowest part, not for the sum.
- The fleet reads `session_hour_models` and `session_hour_tools`. These tables have no day rows, so the fleet takes 1 to 2 s at 30 days and 3 to 6 s at 90 days. It is on its own view, `/people?view=team`, so the people view does not wait for it.
- The person trend runs `by_person/2` for 8 weeks, 4 at a time, with one read of the spans. The profile reads 6 rollup queries, and the configuration groups read the session configuration events of the person.

### Timings

Paired runs on `geared_scale_hh` (`main` at 0b8ca57 has the same data and code for the calls below). "main" runs the calls of the LiveViews at 0b8ca57, and "branch" runs the calls of this branch, alternately, 5 rounds after a warm-up run. The cells are the median, in milliseconds. The load average was 8 to 10 from other work, so a 90-day cell can change by 40% between rounds.

| Work | main, 30 d | branch, 30 d | main, 90 d | branch, 90 d |
|---|---|---|---|---|
| `/people` | 1,464 | 1,500 (+2%) | 10,047 | 9,579 (−5%) |
| `/people`, numbers after the other calls | 1,528 | 2,259 (+48%) | 9,810 | 12,318 (+26%) |
| `/people/:person` | 1,692 | 2,184 (+29%) | 6,835 | 6,163 (−10%) |
| `/people?view=team` | – | 1,127 | – | 3,407 |

- `/people` is within 10% of `main` at 30 and 90 days, because the per-person numbers run next to the other calls.
- The second row shows the extra work for the database: about 0.7 s at 30 days. At 90 days the previous window is before the oldest data, so only one window runs.
- The person page is 29% slower at 30 days. The trend reads 8 weeks of deliveries. The next step is to give the trend the human time and the deliveries of the period that the page reads already.

One run of `priv/repo/scale_bench.exs` with 5 runs for each cell, under the same load:

| Page | 30 d | 90 d |
|---|---|---|
| `/people` | 2,496 ms | 8,921 ms |
| `/people?view=team` | 1,937 ms | 6,446 ms |
| `/people/:person` | 4,322 ms | 5,249 ms |

## 20. Team weeks: change impact, parallel sessions and drivers

The change impact on `/changes`, the chart of parallel sessions on `/people` and the page `/drivers` read one row for each team and week (`Geared.Analytics.TeamWeeks`). The rows come from the rollups and from the pull request tables, in six queries that run at the same time. Each query groups its rows by team and week, so the number of queries does not grow with the number of weeks:

- `session_hours` (with `hours: true`): the spend, the sessions and the people of each team week.
- `session_spans`: the human time, cut at the week edges, with `Timing.human_sql/0` and `Timing.union_seconds/2`, and the run time of the sessions for the parallel sessions.
- `session_turns`: one count for each distinct feature tuple. Elixir classifies each tuple once (`TurnClasses.classify/2`).
- `session_hour_decisions`: the approvals by a person and by a rule.
- `session_hour_tools`: the distinct MCP servers of each session. The query reads only the tool rows that start with `mcp__`. The first version counted the servers over all tool rows and took 4.8 s at 13 weeks.
- `pull_requests`: the deliveries, with the team and the mode of their session, as `Geared.Analytics.Overview` finds them.

The weeks start at a whole UTC hour, so each hour row falls into one week. The day rows have no day column, so these queries read the hour rows.

A test compares the outcomes of one week with `Analytics.overview/1`.

Timings on `geared_scale_hh` from this branch before its rebase onto fe23004 (all migrations at that time, with the rollups of the human segments, 359,379 sessions in 15 teams), from `priv/repo/scale_bench.exs`: median of 3 runs after a warm-up run, with the 15 s timeout. The laptop had a load average of 9 to 11 from other work during the runs, so all numbers are high. The rows `/people` and `/changes` are the code of `main` (0b8ca57) without the new parts, measured in the same run as the base. The other rows are the new parts, which add to these pages.

| Work | 30 days | 90 days |
|---|---|---|
| `/people` (main, without the chart) | 3.2 s | 9.4 s |
| `/changes` (main, the comparison only) | 22 s | 10 s |
| Change impact (`Impact.estimate/4`, 10 weeks at 30 days, 12 weeks at 90 days) | 1.9 s | 2.2 s |
| Parallel sessions on `/people` (4 and 12 weeks, with the trend) | 0.71 s | 2.2 s |
| `/drivers` (4 and 12 weeks, the matrix) | 0.62 s | 2.1 s |

The comparison of `/changes` at 30 days varied from 10 s to 22 s between runs under this load. In section 11 it took 2.4 s on an idle laptop.

An earlier run on `geared_scale_phasec` (119,793 sessions, load average 11 to 18, before the human segments) gave 1.4 s and 1.5 s for the change impact, 0.53 s and 1.5 s for the parallel sessions, and 0.42 s and 1.3 s for `/drivers`. The new parts do not meet the 90-day target of 1.5 s on `geared_scale_hh` under this load.

- `TeamWeeks.rows/4` alone took 0.21 s for 4 weeks and 1.3 s for 13 weeks on `geared_scale_phasec`, with a load average of 12.
- The change impact reads up to 12 weeks for each change, so its time does not depend on the range of the page. It adds to the comparison of `/changes`.
- A second version took the run time of the parallel sessions from the turn intervals inside the merged human segments of each person, so a long turn counts in full while the person is active. It swept the starts and ends of both kinds of interval in one window pass over `session_turns`. On `geared_scale_hh` with a load average of 9 to 13, it took the parallel sessions from 0.71 s to 2.2 s at 30 days and from 2.2 s to 9.4 s at 90 days, and `/drivers` from 2.1 s to 6.7 s at 90 days. The sort of about 500,000 events for 4 weeks is most of it. So Geared keeps the run time from `session_spans`, with the limit in the README. A rollup of the merged human intervals of each person would make the sweep cheap.
- The bootstrap of the impact (3 metrics, 2,000 samples) and of the trend (200 samples of 24 fits) takes less than 0.1 s.
- The slowest queries at 13 weeks on `geared_scale_phasec`: the hour rows of `session_hours` (1.2 s), the MCP servers (1.1 s), the turns (0.8 s) and the human time (0.5 s), at the same time.
- The demo data has 4 teams and 28 days: at most 16 team weeks, and fewer with 5 people. So the drivers page shows "Not enough data" there, and the change impact shows "Not enough data" for the platform change.

## 21. Prices at build time

Codex sends tokens and no cost. Before this change, ingest stored an estimate in each event (`cost_estimated`). A price that came later did not price the old events, and a corrected price did not change them.

The design:

- One cost rule (`Geared.Activity.Prices`): the cost that the agent reports (`cost_usd` without `cost_estimated`), else the tokens times the price of the model at the time of the request, else NULL. The rule ignores the estimates that older releases stored in the events, so no backfill of events is necessary.
- Ingest stores the tokens only. The builders of `session_hours` and `session_hour_models` apply the rule through a price CTE (`Prices.sql/0`), so the edges of a window and the queued sessions get the current prices at read time. The session page runs the same SQL.
- A price applies from a UTC date until the next price of the model (`config :geared, :model_prices`). A price without a date applies from the start of the data.
- `Geared.Rollups.reprice/0` queues sessions with estimated or unpriced requests when the price fingerprint changes. The queue entries and the new fingerprint commit together. Pages calculate the current cost from raw data until the worker refreshes each session.
- `session_hour_models` has a new column `estimated_cost`. The migration sets the fingerprint to NULL, so the first tick after the deploy builds those sessions again and fills the column.

Pricing each page at read time would need every reader of the stored cost to join the requests with the prices. The hour and day rows do not keep the model, so that is a rewrite of most pages.

Limits:

- Rows older than the retention limit keep their prices, because their raw rows are gone.
- The split of a reported cost by token type keeps the prices of its build. A change of an Anthropic price does not build the Claude Code sessions again.
- The savings use the price of today, not the price at the time of the request.

Timings on `geared_viz_scale` (96 people, 3.56 M events, 32,108 sessions, 6,371 of them with Codex estimates), read-only, with a load average of 8 to 9 from other work on the laptop:

| Work | Before | After |
|---|---|---|
| `session_hours` builder for the 6,371 sessions | 3.1 to 6.4 s | 2.9 to 5.4 s |
| `session_hour_models` builder for the 6,371 sessions | 0.68 s | 0.68 to 0.74 s |
| Sessions to build again (`session_hours` query) | none | 0.05 s |
| `Analytics.headline/1`, 7, 30 and 90 days | | 0.014, 0.032 and 0.057 s |
| `Analytics.priced/1`, 7, 30 and 90 days | | 0.018, 0.040 and 0.069 s |
| Session page, largest Codex session (198 events) | | 0.005 s |

The first version of the price join read the model of every event and was about 10% slower for `session_hours`. The join now reads the model of the requests only.

All builders for the 6,371 sessions took 40 s in one run (savings 17 s, spans 9 s, turns 5 s, hours 5 s) and 81 s in the next run. The load of the laptop was not recorded for these two runs. The delete and the insert were not timed on the shared database. So the first reprice after the deploy, or after a price change, takes 1 to 2 minutes on this data, under the rollup lock. On `geared_demo` it builds 86 sessions. The builder sums of cost before and after are equal on `geared_demo` ($9,224.26) and `geared_viz_scale` ($538,258.38). The estimates per event differ by less than 4e-13 USD in total.
