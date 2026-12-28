# Where Geared spends time on analytics

This study covers revision `5718511`. The results use generated data. The recommendations describe that revision. See [current rollup behavior](../rollups.md) for later changes.

**Keep PostgreSQL. Reduce the work that each new event triggers first.** The number of people alone does not predict the load.

Two independent costs matter. The worker reads long sessions repeatedly. Pages also compute findings for areas that the user did not open. Sharing the result helps the second problem. It cannot fix the first.

The [consumer inventory](analytics-consumers.md) maps the pages, 29 chart views, exports and background jobs to their calculations. The [refresh review](analytics-refresh.md) traces inserts, corrections, access rules and data expiry.

## Local measurements

The largest seed had 6,419,931 events. Its largest session had 264 summarized events. The separate turn test covers longer sessions.

The following results cover November 23 through December 22, 2026, in UTC. Each database finished preparation before any timed run. The 500-person worker processed 51,447 sessions in 568 seconds with offline batches. This time excludes seeding, table sorting and the final vacuum.

| People | Events | Sessions | Merged AI-assisted PRs | Human hours | Agent hours in supervision | Token spend in USD |
|---:|---:|---:|---:|---:|---:|---:|
| 10 | 135,849 | 1,081 | 228 | 1,557.45 | 1,515.92 | 1,270.66 |
| 100 | 1,288,997 | 10,341 | 2,288 | 14,716.56 | 14,317.38 | 14,130.01 |
| 500 | 6,419,931 | 51,447 | 11,749 | 73,200.28 | 71,225.58 | 70,847.48 |

The table shows median elapsed milliseconds from three runs. Some rows share work. Do not add the rows to estimate page time.

| Calculation | 10 people | 100 people | 500 people |
|---|---:|---:|---:|
| Overview | 35 | 234 | 1,110 |
| Supervision by person | 58 | 411 | 2,064 |
| Human time | 19 | 142 | 715 |
| Spend total | 6 | 13 | 42 |
| Delivery rows | 2 | 25 | 81 |
| Setup last event by source | 16 | 143 | 870 |

At 500 people, the first Setup query took 2,693 ms. Later runs took 870 and 571 ms. Overview and supervision each include a separate human time calculation when called without prepared inputs.

### Repeated findings

| People | Three separate calculations | One shared calculation | Identical ordered results |
|---:|---:|---:|---|
| 10 | 173 ms | 61 ms | Yes |
| 100 | 1,029 ms | 301 ms | Yes |
| 500 | 5,806 ms | 1,781 ms | Yes |

At each size, the separate calls ran 147 SQL statements. The shared call ran 49. Both had 28 distinct combinations of SQL and parameters. At 500 people, cumulative query time fell from 25.63 to 7.49 seconds across concurrent tasks. One shared call still takes most of a 2 second page budget. A single page would see no benefit from sharing across pages on its first visit.

### How the comparison works

The [report probe](analytics-bench.exs) calls the application functions directly on separate seeded databases. It uses all teams, agents and people for 30 UTC days ending after the last event. It checks that the queue is empty. It then counts rows, so the first measurement can already have data in memory.

The machine had 10 cores and 16 GB of memory. Local PostgreSQL 17.12 used 128 MiB of shared buffers, 4 MiB of work memory and just-in-time compilation. The test connection pool had 20 connections. The probe excludes Phoenix rendering, network latency and live ingestion. This experiment measures the cost of calculations. It cannot predict production page latency.

Each run compares the overview with delivery rows, spend and human time. It also checks the sum of human time across named people. The seed has no anonymous people. These checks compare application calculations that share some code. They cannot independently prove that the seed or all metrics are correct.

The last experiment calls [area_findings](https://github.com/geared-team/geared/blob/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared_web/leverage.ex#L17) for Permissions, Spend with Waste, and Context. It then calls `Analytics.findings` once and applies the same path filters. It checks the full ordered results for equality. The navigation query is empty. Real pages must apply their own range to each link. The shared calculation always runs second. Query counts give a more reliable comparison than the elapsed time of one pass. Unique query counts use a hash of SQL and parameters.

### A separate test for one long session

The [turn probe](analytics-turns.exs) runs the application SQL against a temporary events table. It uses one turn per 20 events, 200 characters of padding per event and 64 MiB of work memory. It runs each case three times with PostgreSQL execution plans and checks the turn count.

| Events | Turns | Pairs discarded by the next-cycle join | Median execution time |
|---:|---:|---:|---:|
| 1,000 | 50 | 2,451 | 3.6 ms |
| 10,000 | 500 | 249,501 | 40.8 ms |
| 120,000 | 6,000 | 35,994,001 | 2,365 ms |

The [join](https://github.com/geared-team/geared/blob/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared/rollups.ex#L439) matched on session ID and checked the next cycle afterward. This plan compared nearly every turn with every other turn in one session.

The prototype reads the next prompt with a SQL window over consecutive cycles. It took **321 ms** for 120,000 events with default join settings. The original query took 317 ms when the test discouraged merge joins and nested loops. That setting applied only to the test transaction. Keep the server defaults.

The window query returned identical rows for the 6,000 turns, 500 turns with mixed prompt timing and 1,774 turns from 500 seeded sessions. The comparison includes every output column and preserves duplicates. The local plan wrote no temporary blocks. The 7.4-fold local gain applies only to this test.

## What I would change

1. **Remove the next-cycle join from the turn builder.** Verify the candidate with late prompts, identical timestamps, missing stops, prompt IDs and child sessions. Compare complete rows on ordinary and long sessions. Keep the old builder for comparison until the results match. Measure the actual insert with a backlog. The local test measures the select only.
2. **Read less history during refresh.** Start with savings. Read a small set of request and tool fields once per batch. Derive counts, hook precedence and tool sizes from the same input. Preserve the exclusion of nested Codex calls. Keep only the fields the calculation needs. Measure the database reads and worker memory before storing a new table. Retain the existing calculation when input history is incomplete.
3. **Limit work on each page.** Load the main totals first. Share human intervals between the overview and supervision, as [ChartPeople](https://github.com/geared-team/geared/blob/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared_web/chart_people.ex) already does for its callers. Load only the finding types that the page needs when their ranking is independent. For shared rankings, calculate the complete result once per authorized selection and data revision. Let concurrent requests wait for that calculation. Apply link parameters after selection. Keep a failed finding separate from the main totals.
4. **Remove the full event scan from Setup.** [Activity.last_seen](https://github.com/geared-team/geared/blob/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared/activity.ex#L154) asks for one maximum per agent and source. Store the maximum event time for each pair on insert. An older event cannot move it back. Recalculate affected pairs after deletion or expiry. Verify the result against the grouped query before switching.
5. **Extend incremental updates only where the inputs allow it.** Keep the existing queue and summaries. Record each affected hour for additive facts. Rebuild that hour and its parent day. For ordered events, keep a full replay until a saved boundary can reproduce the previous turn and the next one. A new prompt source can change the classification of the whole session.

### Shared calculations and filters

Keep four inputs. Calculate ratios from the selected totals. A person can run two agents at once. The same pull request can have several linked sessions. A single table of daily counts by team cannot answer every question.

| Measure | Store or reuse | Rule for reports and links |
|---|---|---|
| Deliveries | One AI-assisted pull request with its first link, ownership, mode and merge time | Count once by merge time. Use interactive deliveries for deliveries per human hour. A direct push does not count. |
| Human hours | Interactive presence intervals with person and session identity | Apply access and time filters, clip intervals and merge overlaps per person. Keep anonymous sessions separate. |
| Agent hours | Interactive turn intervals and separate reported time deltas | Keep the supervision definition for comparisons. Label reported time separately. Human and agent time can overlap. |
| Token spend | Hourly request costs by session and model, with price coverage | Sum by request time. Include work without a merge. Keep unknown prices separate from zero. Label full session cost separately from selected model cost. |

Use one consistent read for the values shown together. A shared result must include the authorized scope, filters, time bounds, time zone and comparison period in its key. Track the revisions of its inputs, including team membership, pricing, GitHub and summary completion. Recheck access before reuse. An event timestamp alone misses late arrivals and corrections. A user who loses access must immediately lose the old result.

Use [the refresh checks](analytics-refresh.md#verification-before-release) before release. Compare page totals, links and exports on the same data. Include partial hours, concurrent sessions, missing prices, late events, owner changes and expired history. Track the oldest pending change, work per batch, temporary writes and database wait time. Include the time to show findings separately from the time to show totals.

I would test a target of 2 seconds for default pages and 3 seconds for filtered pages at the 95th percentile. Repeat the test during ingestion with long sessions. Three local runs cannot establish these percentiles. Reconsider the database choice only after measuring the remaining work.

## Reproduce locally

Use a separate checkout of revision `5718511`. Copy the three `analytics-*.exs` files from this directory into `docs/research/` in that checkout. The probes depend on the SQL and application functions at that revision.

Use a dedicated empty test database for each size. The seed writes data and reorganizes tables. Run from the repository root with the project dependencies installed. Choose a new partition name for each run.

```sh
export MIX_ENV=test
for n in 10 100 500
do
  export MIX_TEST_PARTITION="study$(date +%s)_$n"
  export DBNAME="geared_test_$(elixir -e 'IO.write(:erlang.phash2(File.cwd!()))')$MIX_TEST_PARTITION"
  mix ecto.create && mix ecto.migrate || exit 1
  GEARED_SEED_PEOPLE=$n GEARED_SEED_TEAMS=$((n / 10)) GEARED_SEED_DAYS=30 mix run --no-start -e '
    opts = Application.fetch_env!(:geared, Geared.Repo)
    true = opts[:database] == System.fetch_env!("DBNAME")
    Application.put_env(:geared, Geared.Repo, Keyword.put(opts, :ownership_timeout, :infinity))
    {:ok, _} = Application.ensure_all_started(:geared)
    Logger.configure(level: :warning)
    [[false]] = Geared.Repo.query!("SELECT EXISTS(SELECT 1 FROM events)").rows
    Code.require_file("priv/repo/scale_seeds.exs")
  ' || exit 1
  mix run docs/research/analytics-prepare.exs || exit 1
  mix run docs/research/analytics-bench.exs || exit 1
  if [ "$n" = 10 ]; then mix run docs/research/analytics-turns.exs || exit 1; fi
done
```

The study used copies of an empty migrated test database. All three seeds wrote their data. The sandbox connection timed out during the final table sort at 500 people. I finished the same sort and vacuum in PostgreSQL directly. The command above removes the sandbox ownership timeout for the seed process. The [preparation script](analytics-prepare.exs) uses the existing worker with larger batches for offline preparation. The first two databases used 2,000 sessions per batch with default PostgreSQL settings. The largest used 5,000 with 64 MiB of work memory, a random page cost of 1.1 and compilation off. Those settings apply only to preparation. Each measurement starts a new process. Dates and totals can vary with the seed date.
