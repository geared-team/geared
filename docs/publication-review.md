# Publication review

This review covers tracked working files and Git objects reachable from local references. It excludes untracked files, unreachable objects and the separate Gitleaks review.

## Completed checks

- Gitleaks scanned local history with merge diffs and a clean source snapshot. Both scans reported only development and test keys. Production reads a separate key.
- The two prototype scripts read `GEARED_GIT_AUTHOR` instead of using a personal author filter.
- The GitHub test samples now use synthetic identifiers and minimal fields. The tests still cover reviews, check results, commit links and human baselines.
- The project includes a `NOTICE` file. The `priv/static` directory contains the MIT notices for topbar and Heroicons.
- The source build and restore test ran without a hosted account, production credentials or a bundled client.

## Review before publication

| Path | Category | Remaining check |
| --- | --- | --- |
| `docs/spikes/analytics-study.md` | Production observation times, small group activity, session volumes and database capacity | Approve the measurements for publication or replace them with results from generated data. |
| `fly.toml`, `README.md` | Deployment identity and service hostnames | Confirm which deployment details belong in public examples. |

## Verify fixture provenance

These checks concern possible links to actual activity. A realistic identifier alone does not establish that a fixture identifies a person.

| Path | Category | Remaining check |
| --- | --- | --- |
| `test/support/fixtures/claude*.json`, `test/support/fixtures/codex*.json` | Recorded telemetry, stable identifiers, timestamps, usage, platform versions and tool names | Verify that the remaining identifiers cannot link the samples to private sessions. |
| `test/support/fixtures/claude_mcp_capture.json`, `test/support/fixtures/claude_skill_logs.json` | Account fields, skill names, tool inputs and tool parameters | Confirm that the account details and nested tool data are synthetic or safe to share. |
| `test/support/fixtures/codex_logs.json`, `test/support/fixtures/codex_logs.pb`, `test/support/fixtures/codex_logs.pb.json` | Shell arguments and a local project path | Confirm that the example path and command came from a safe capture. |
| `test/support/fixtures/*.pb`, `test/support/fixtures/*.pb.json` | Binary and decoded copies of telemetry | Regenerate both copies after any redaction. All four binary files decoded to their companion JSON during review. |

## Review the history intended for release

Changes to current files leave earlier versions in Git history.

| Path or Git object | Category | Remaining check |
| --- | --- | --- |
| Git commit headers and messages | Author and committer identities, contact details, time zones and personal references | Confirm consent for the identities and contact details in the history intended for release. |
| `docs/design/clickhouse.md`, earlier versions of `docs/design/ux-fixes.md`, `fly.toml` | Personal references, deployment details and operational measurements | Check older versions separately from the current documents. |
| `client/tests/fixtures/*_hooks.jsonl`, `test/support/fixtures/transcripts/**/*.jsonl` | Historical hook and transcript samples, prompt fields, working directories, commands and output | Confirm that the example data and embedded text contain no private activity. |

## Images and third-party notices

| Path | Category | Status or remaining check |
| --- | --- | --- |
| `priv/static/*.png`, `priv/static/favicon.ico`, `priv/static/favicon.svg` | Application icons and image metadata | The raster icons contain file timestamps. Decide whether to strip them. The tracked image inventory contains no dashboard screenshots. |
| `priv/static/fonts/*.woff2`, `priv/static/fonts/*-OFL.txt` | Font copyright and SIL Open Font License notices | All four current font families have notices with license text. Keep these files with the fonts. |
| `assets/vendor/heroicons.js` | Icon integration | Verify the provenance of the Tailwind integration script. |
| `LICENSE` | Project license | Confirm the server license before publication. |
