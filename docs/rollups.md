# Rollups: design

This document describes how Geared keeps the pages fast with the data of a real company. The targets are 500 ms at 30 days and 1.5 s at 90 days. Step 0 (section 3) and the rollup tables (sections 4 to 9) exist. Section 11 has the timings with the rollups.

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
| People, person | `session_hours` (sessions, active days, agents, seats), `session_turns` (agent hours, peaks, waits), `session_spans` (human hours) |
| Delivery, outcomes, configurations | `session_hours`: the sessions of the window and the cost of each session. The pull request tables stay as they are. |
| Permission prompts | `session_hour_decisions`: tool, command, decisions by person and by configuration |
| Session page | none: it reads the rows of one session through the `session_id` index |

## 5. Tables

`Geared.Rollups` owns the tables. Each row belongs to one session and has `session_id`, `root` (the main session of a Codex subagent thread, else the session), `agent`, `team` and `person`.

- `session_hours`: one row for each session and hour. Events and metric points, the first and last time, requests, priced requests, cost, estimated cost, the four token types, API errors, tool calls and failures, calls of edit, shell and web tools, approvals by hand, hook commits, the project, the commit count and the keyboard seconds from OpenTelemetry, and the mode and the commits of the main session.
- `session_hour_models`: the same key with the model, the thread class (main, subagent, overhead), the subagent type and the session age bucket. Requests, priced requests, cost, the four token types, and the cost of each token type at list price.
- `session_hour_tools`: the same key with the tool and the skill. Calls, failures, OpenTelemetry sizes, hook sizes, and whether the session has hook sizes.
- `session_hour_decisions`: the same key with the tool and the command prefix. Decisions, by a person, rejected and by the configuration.
- `session_turns`: one row for each turn of a main session: the prompt, the end of the turn, the next prompt, the end of the human interval, and whether the prompt is short. Waits, human intervals and prompt counts come from these rows.
- `session_spans`: the merged human intervals (engaged spans) of each interactive main session. The human time of people and teams merges these rows, about 5 times fewer than the turns.
- `session_savings`: one row for each session, hour, savings rule and label, with the estimate and the number of entries. The rule `combined` has the estimate without overlap.

`session_facts` got the facts that a session can only gain: `person` (also from hook rows), `root` and `thread_type` of a Codex thread, `acted` (a person answered a prompt by hand, or keyboard time), `hooked`, `committed` and `delivered`. The mode comes from these facts, so `Geared.Analytics.Modes.of/1` reads one table.

Changes to the planned design:

- Other tables for time. `session_intervals`, `session_waits` and the human prompts became `session_turns` (one row for each turn) and `session_spans` (the merged human intervals of each session). Measures stay on the raw metric points: they are few, and Codex sends them without a session.
- The team, the person and the agent of a rollup row are those of its session (the OpenTelemetry team and person when the session has them), not of each raw row. So a hook row without a person counts for the person of its session, on every page. The filters work the same way on all tables.
- A Codex subagent thread is part of its main session on every page: in the session counts, the spend flow, the spend without a commit, the session costs of delivery, outcomes and configurations, the work types and the mode split. The link of a thread is a session fact for all time, not only for one day around the window. This fixes the known gap of the thread work.
- People, the loom and the seats count the rows with a kind from all sources, not only OpenTelemetry rows. Rows without a kind are in no rollup.
- The hook sizes rule of the context page (`hooked`) is a fact of the session for all time, not for the window.
- The savings estimate of a request comes from its whole session, also the requests after the end of the window. Before, a session ended at the end of the window.
- Pages load their data once on the first visit, when the socket connects. The first HTML shows that the data loads.

## 6. Equal to raw

- One SQL builder for each table (`Geared.Rollups.build/2`) makes the rows from the raw rows that match a filter. The refresh, the backfill and the edges of a window use it. Savings use one Elixir builder (`Geared.Analytics.Savings.rows/2`), because the rules are Elixir.
- Ingest locks no rollup row. Each insert adds its sessions to `rollup_queue`, in the insert transaction, and adds rows only. The hook insert now runs in a transaction too.
- One job (`Geared.Rollups.Worker`, every 2 s) builds the rows of the queued sessions again: in one transaction it deletes their rows and inserts new rows, then deletes the queue rows that it saw. An advisory lock keeps one job at a time, also with more than one node. So no two refreshes of one session meet, and the planned merge job and the `RETURNING id` sums are not necessary. A session gets rows again after each new row, so late rows, duplicates, a late prompt origin and a late link of a thread need no special rule.
- The threads of a session get new rows with it, because their rows carry the mode and the commits of the main session.
- A page reads the stored rows of whole hours only for sessions that are not in the queue. It builds the queued sessions from raw rows. So a page gives the same result before and after the job, and the job can be late without wrong numbers.
- A refresh does not build rows older than the retention limit again, because their raw rows are gone.
- `test/geared/rollups_test.exs` inserts rows through `Geared.Ingest.ingest/2` and `Geared.Ingest.hook/2`: duplicates, late rows, rows on both sides of an hour edge, a session over the window start, a thread with a late link and a late commit of its main session. For each page function, it compares the results before the job (raw rows), after the job and after a backfill, for windows that start and end inside an hour, with team, person and agent filters. Both sides share the builder, so the other tests check that the builder follows the rules of each page.

## 7. Edge hours

A window `[since, until)` reads the stored rows of the whole hours inside it. It builds the rows of `[since, next hour)` and `[last hour, until)` from raw rows through the same builder, with the `time` index.

The hours are UTC. A day in the dashboard time zone is a set of whole hours when the offset of the zone is whole hours. A zone with a 30 or 45 minute offset is not supported: its days and hours of the series would be wrong.

Turns have exact times, so a window cuts them at `since` and `until`, without an edge rule. A prompt counts in the window of its time, and a wait in the window of the prompt that ends it.

Savings estimates come from the whole session of each request. The whole hours come from `session_savings`. The requests of the edges and of the queued sessions get their estimates at read time, from their whole sessions.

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
- The job and the backfill hold the same advisory lock. The job deletes the queue rows first (`DELETE ... RETURNING`) and builds exactly those sessions, so a queue row that commits later stays for the next run.
- Each backfill batch also builds the session facts of its sessions again, so facts that an older release wrote during the deploy get the new columns.

Known limits:

- During a rolling deploy, nodes of the older release add rows but do not queue their sessions. If such a row has a time after `backfill_before`, no batch builds it. After such a deploy, set `backfill_before` to the current hour again, and the job builds the history again.
- While a session is in the queue, a page builds it from raw rows, so its hours before the retention limit are missing until the job runs (at most a few seconds).
- The price list, the tool categories and the timing limits are in the stored rows. After a change of one of them, set `backfill_before` to the current hour, so the job builds all rows again.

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
