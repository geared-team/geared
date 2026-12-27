# Size a Geared server

Home took the most time at 500 people. The median refresh took 1.10 seconds. The 95th percentile (p95) reached 2.33 seconds for one reader. Test Home on your hardware before you set a response time target.

## Synthetic results

Each group represents people who send events over seven days. Only one client reads the dashboards. The 90-day column gives a projection. All other columns show measurements.

| People | Sessions | Events | Growth in 7 days (MB) | Estimate for 90 days (GB) | Build summaries (s) | Home p95 (ms) | Spend p95 (ms) | Hook p95 (ms) | App RSS (MiB) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 5 | 118 | 14,047 | 19.6 | 0.25 | 0.5 | 116 | 43 | 1002 | 82 |
| 20 | 471 | 57,961 | 74.3 | 0.96 | 0.9 | 92 | 43 | 1005 | 104 |
| 100 | 2,281 | 285,496 | 351.6 | 4.52 | 5.7 | 334 | 61 | 1003 | 92 |
| 500 | 11,592 | 1,441,071 | 1,709.7 | 21.98 | 109.0 | 2330 | 234 | 1006 | 87 |

The one-second buffer timer accounts for most of the hook latency. These serial requests cannot show maximum throughput. The run did not test concurrent readers, ingestion during reports, longer date ranges or a backlog of summaries.

Other tasks ran on the same host. The shared checkout changed between groups, including a maintenance migration and ingestion counters. Small differences can reflect host load or code changes. Each group used the same generator, date range and request sequence.

## Choose a starting size

For a pilot with Geared and PostgreSQL on one host, use these estimates. The run did not verify minimum hardware requirements.

| People | Virtual CPUs | RAM | SSD for database and maintenance |
| ---: | ---: | ---: | ---: |
| 5 to 20 | 2 | 4 GiB | 20 GB |
| 100 | 4 | 8 GiB | 40 GB |
| 500 | 8 | 16 GiB | 100 GB |

Reserve separate storage for backups. The disk estimates allow for 90 days of data, temporary copies and logs. The CPU and memory estimates allow for background work. During the 500-person run, one PostgreSQL process reached 211 MiB of resident memory in five-second samples. This value includes shared pages. Do not add the process sizes to estimate total memory.

Estimate 90 days of growth by multiplying the seven-day measurement by 90/7. The estimate assumes the same activity and no deletion. Geared keeps all rows by default. A raw data limit still keeps summaries and delivery links. PostgreSQL can reuse space after deletion.

Measure the daily change after the first full workweek. Increase the disk allocation before the remaining space falls below your maintenance and recovery needs.

Test the target machine with the expected number of readers and senders. Check the time to refresh Home, the age of pending summaries and the free memory during backups. Each PostgreSQL query can run several sorts. Ten connections with one 64 MiB sort each can use 640 MiB in addition to shared buffers.

## Repeat the measurement

Run `scripts/capacity.sh` from the checkout with the project dependencies, PostgreSQL 17 tools and `unbuffer` on the path. Run it as a regular user. The script creates a private PostgreSQL cluster under `/tmp`. It uses only a Unix socket. It creates a database for each group and removes the cluster on exit.

The run on 27 December 2026 used a shared Apple M2 Pro with 10 CPU cores and 16 GiB of RAM. The Mac used a local SSD. PostgreSQL 17.12 and Geared ran on the same Mac. Both ran at low priority. PostgreSQL used 128 MiB of shared buffers and no parallel query workers. Elixir 1.20.5 used two Erlang schedulers, four database connections and 64 MiB of `work_mem` per sort.

- The scale generator created seven complete UTC days, from 20 through 26 December. It assigned up to ten people per team. Attendance varies. An active person starts three to eight sessions per weekday. One person starts one session per weekend day.
- The generator sorts the event and metric tables by time. The script builds the stored summaries in batches of 256 sessions and checks that no work remains. The regular worker uses batches of 16 sessions.
- Growth equals the change in `pg_database_size` from the empty migrated database through the final `VACUUM ANALYZE`. It includes indexes, payloads and summaries. It excludes PostgreSQL write-ahead logs, backups and temporary space for maintenance.
- One connected LiveView client reloads the same seven days on each page. The timer includes the server queries, rendering, asynchronous work and LiveView test client processing. It excludes the initial connection, network and browser.
- The script then sends one Codex `Stop` event per request to `POST /v1/hooks`. It waits for each response and checks that PostgreSQL stored all 21 distinct sessions. The ingestion buffer uses its normal one-second timer. The test skips production authentication and network transport.
- Each operation has one warm-up and 20 timed samples. The p95 value is the 19th fastest sample. The app column shows the largest resident set size (RSS) after a timed request. It includes Mix and the test client. It excludes PostgreSQL and can miss brief peaks.
