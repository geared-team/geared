# Development and tests

## Run Geared with Elixir

You need Elixir 1.18 or later and PostgreSQL 15 or later.

1. Run `mix setup` to install dependencies and create the database.
2. Run `mix phx.server`.
3. Open http://localhost:4000.

Set `GEARED_TIMEZONE`, for example `America/Sao_Paulo`, to put the day and week buckets of the charts in your time zone. The default is UTC.

## Demo data

`priv/repo/demo_seeds.exs` is a development tool. Geared shows only real telemetry. The script generates 28 complete UTC days through yesterday for 4 teams and 22 people. Each person starts on the first workday. One person is on call each day. About 15% of the sessions are autonomous. One person runs 4 to 6 sessions in parallel, one person works in the evening and on weekends, and some people stopped two weeks ago. A seat is idle only after 30 days without use, so their seats still count as active. The data also has three changes. Platform switches its main Claude Code requests to Sonnet 5.5 after the change 12 days ago. Growth starts to use a review skill 6 days ago, and opens more pull requests. A CI change for growth has no effect and shows the overlap warning. It also makes sessions for each savings rule: small sessions on Opus, very long sessions, a large skill and a tool with large outputs. It also adds direct pushes. Regular Claude Code sessions send their installed skills: project skills for each team and personal skills for each person. Growth adds `pr-review` with the review skill change and runs it in 70% of its sessions. `legacy-release` and `ios-build` are installed and never run. Use a new, empty database for each run.

Both scripts use one timeline for prompts, requests, tools, approvals and turn ends. Each Claude Code request reports the cost of its tokens at the configured price on the request date. Geared estimates Codex costs from tokens when it builds the totals. A pull request stays open if its simulated close time is after the last complete day.

```sh
GEARED_DEV_DB=geared_demo mix ecto.create
GEARED_DEV_DB=geared_demo mix ecto.migrate
GEARED_DEV_DB=geared_demo mix run priv/repo/demo_seeds.exs
GEARED_DEV_DB=geared_demo GEARED_GITHUB_TOKEN=unused GEARED_GITHUB_SYNC=off PORT=4001 mix phx.server
```

## Scale

`priv/repo/scale_seeds.exs` makes the data of a large company: 200 people in 15 teams, 180 days, and 3 to 8 sessions per active person on weekdays. One person runs one session each weekend day. OpenTelemetry goes through the ingest path. The hook rows come from the same functions as the hook endpoint. Use a separate database:

```sh
GEARED_DEV_DB=geared_scale mix ecto.create
GEARED_DEV_DB=geared_scale mix ecto.migrate
GEARED_DEV_DB=geared_scale mix run priv/repo/scale_seeds.exs
```

An earlier version produced the following sample on a laptop with 10 cores. Generation took 4 minutes. Sorting took 6 more minutes.

- 119,793 sessions.
- 13.3 M events: 4.5 M tool results, 4.5 M hook tool sizes, 2.2 M model requests, 1.2 M turn ends and prompts from the hook, 480,000 prompts, 180,000 commits, 120,000 configuration fingerprints, 73,000 permission decisions and 39,000 pull request links.
- 320,000 metric points and 440,000 payloads.
- 39,000 agent pull requests, 3,000 human pull requests and 10,500 direct pushes.

The database is 8.8 GB, and 10.5 GB with the indexes and the session facts. The events table is 8 GB of it.

The timings of each page and a design for faster pages are in `docs/rollups.md`. At this size, most pages take seconds, and some pages pass the 15 s query timeout at 90 and 180 days.

Geared sets `work_mem` to 64 MB for its database connections, so Postgres keeps the sorts of the pages in memory. Each connection can use this amount for each sort, so make sure that the database server has the memory for the pool size (10 connections by default).

Geared sets `work_mem` to 64 MB in the startup packet when it connects. PgBouncer refuses a startup parameter that it does not know, so set `ignore_startup_parameters = work_mem` in `pgbouncer.ini`. PgBouncer then ignores the value, so also set it on the database role: `ALTER ROLE geared SET work_mem = '64MB'`.

## Tests

The tests use Postgres, synthetic telemetry, Slack response formats and recorded public GitHub responses in `test/support/fixtures/github`. Only a thin network layer talks to GitHub, Slack or the Geared server, and the external tests below cover it.

- **Server:** Run `mix test` to test Community and Cloud in sequence. Use `mix test.community` or `mix test.cloud` to test one edition. Cloud also runs the tests in `cloud/test/`.
- **Client:** run `cargo test` in a clone of geared-team/geared-cli. The tests use a temporary queue folder and a closed port for a server that is down.

The external tests send real requests. They do not run by default.

- **GitHub:** run `mix test.community --only external`. The tests call the public GitHub API without a token. GitHub allows 60 anonymous requests an hour, and one run makes 12.
- **Slack:** make an incoming webhook for a test channel. Then run `GEARED_SLACK_TEST_WEBHOOK=<webhook URL> mix test.community --include external`. The channel gets two digests. Without the variable, the test is skipped.
- **Client and server:** start a Geared server. Then run `GEARED_TEST_SERVER=http://localhost:4000 cargo test -- --ignored` in a clone of geared-team/geared-cli. If the server has ingest tokens, also set `GEARED_TEST_TOKEN`. The test sends one turn end in the session `geared-client-test`.

## Prototype scripts

The `prototype/` folder has Python scripts that read local Claude Code transcripts in `~/.claude/projects`. They compute session time, human attention, skill context use and the outcomes of pull requests that agents opened. Run them with `uv run prototype/<script>.py`.
