# Rollups: design

This document describes how Geared can keep each page under 500 ms at 30 days and under 1.5 s at 90 days, with the data of a real company. Nobody built the rollup tables yet. Step 0 exists.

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
| Overview: spend, idle spend, spend flow, Friction | `session_hours`: cost by session |
| Overview: Ratio, attention, digest | `session_intervals` (human), `session_waits`, human prompts |
| Overview: work types, long sessions, mode split | `session_hours`: tool calls by category, first and last time; `session_facts`: headless |
| Usage | `session_hours`, `session_hour_models`, `session_hour_tools` |
| Context and cost | `session_hour_models` (cost by token type, by session age), `session_hour_tools` (bytes by tool, skills), `session_savings` |
| People, person | `session_hours` (sessions, active days, agents), `session_intervals` (engaged spans, peaks), human prompts |
| Delivery, outcomes, configurations | `session_hours`: cost by session. The pull request tables stay as they are. |
| Permission prompts | `session_hour_decisions`: tool, command, decisions by person and by configuration |
| Session page | none: it reads the rows of one session through the `session_id` index |

## 5. Tables

All tables have `session_id`, `agent`, `team` and `person` in the key, so the team, person and agent filters work as on raw rows.

- `session_hours`: one row for each session, hour and subagent (`agent_id`). Counts of events, requests and priced requests, cost, estimated cost, the four token types, tool calls and tool failures, human prompts and short human prompts, approvals by hand, and the first and last time.
- `session_hour_models`: the same key with the model. Requests, cost and the four token types, and the cost of each token type at list price.
- `session_hour_tools`: the same key with the source (OpenTelemetry or hook) and the tool. Calls, failures, bytes and skill loads.
- `session_hour_decisions`: the same key with the tool and the command prefix. Decisions by a person, by the configuration and rejected.
- `session_intervals`: for each session, its intervals of each type: wall clock, engaged span, agent working time (turn start to turn end) and human response time. One row for each interval, with start and end.
- `session_waits`: one row for each human wait, with its start and its length, for the median wait.
- `session_savings`: one row for each request with an estimate, with the rule, the label and the amount.

## 6. Equal to raw

- One SQL function builds the rows of a table from the raw rows that match a filter. A refresh, a backfill and the edge hours all use this function.
- Do not lock rollup rows inside the insert. The first version of `session_facts` updated one row for each session inside the insert transaction. Two inserts of one session waited for each other, and the tests failed with "deadlock detected". The sum tables must work without locks in the insert:
  - The insert returns the IDs of the rows that it inserted (`RETURNING id`). Duplicate rows are skipped, so they have no ID and count once.
  - The same SQL function sums only the rows with those IDs and adds the sums as new rows. Readers add the rows of a key.
  - A job outside ingest merges the rows of each key into one row, for example each hour. Only this job deletes rollup rows.
- Intervals, waits and savings depend on the whole session. A job outside ingest builds them again for the sessions that got rows, a short time after the last row. It takes one session at a time, so no two jobs build one session.
- Never build again a key or a session that is older than the retention limit, because its raw rows are gone. The backfill must finish before the first retention delete.
- A test inserts rows through `Geared.Ingest.ingest/2` and `Geared.Ingest.hook/2`, with duplicates, late rows and rows on both sides of an hour edge. For each page function, it compares the result from the rollup with the result from the raw rows, for windows that start inside an hour.

## 7. Edge hours

A window `[since, until)` reads the stored rows of the whole hours inside it. It reads the raw rows of the two parts that are not whole hours, `[since, next hour)` and `[last hour, until)`, through the same SQL function. These parts have at most 2 hours of rows, about 6,000 events at this scale, so they take about 10 ms with the `time` index.

The hours are UTC. A day in the dashboard time zone is a set of whole hours when the offset of the zone is whole hours. For a zone with a 30 or 45 minute offset, the tables must use 15-minute buckets.

Intervals and waits have exact times, so a window clips them at `since` and `until`, without an edge rule.

## 8. The two planned changes

`Geared.Analytics.Timing` has the human time and the prompt origin rules below. It computes them from the raw rows at query time. The cycle query in it is the SQL that a builder of `session_intervals` and `session_waits` can use, and `Timing.merge/1` is the merge that a query can do in SQL.

- **Human time as merged intervals.** Human time for each person becomes the union of the human intervals of all sessions of the person, not a sum for each session. A union cannot come from added rows, so `session_intervals` keeps the intervals of each session. A query merges the intervals of a person inside the window with one window-function pass (sort by start, start a new group when an interval starts after the end of the group). A 30-day range has about 60,000 intervals, so the merge takes about 50 ms. A wait over 15 min is time away, with the same limit as the session spans.
- **Prompt origin.** The builder joins each prompt to the origin that the client sends, by `prompt_id`. Only human prompts count in human prompts, waits, human time and modes. A turn end while background tasks run starts no wait. When the origin arrives after the prompt, the refresh of the session builds its rows again.
- **Subagent cost.** `agent_id` is in the key of `session_hours` and `session_hour_models`, so cost splits by subagent without a new query.

## 9. Migration and backfill

- Measured: the `session_facts` backfill over 13.3 M events took 12 s. The six indexes took 89 s together, with `CREATE INDEX CONCURRENTLY`, and ingest goes on while they build.
- Estimated: one pass over the events takes 7 to 10 s on this laptop. The hour tables need one grouped pass each. The intervals and the waits need one sort of all events by session and time. The full backfill takes about 5 to 10 min and adds about 1 GB of tables.
- The backfill runs in time batches while ingest goes on, because each insert refreshes its own keys. It must finish before the first retention delete, because Geared cannot build rollup rows after retention deleted their raw rows.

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

Other:

- Each page loads its data twice on the first visit: once for the HTML and once when the socket connects. The timings above count one load.
- The savings estimates and the waits load rows into Elixir. Section 5 replaces them with `session_savings` and `session_waits`.
