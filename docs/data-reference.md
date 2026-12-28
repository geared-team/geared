# Team size, storage and retention

## Team size

Every page shows its numbers for teams of all sizes, also for a team of one person. Geared hides no number, chart, row or page because a group has few people.

The roles decide what each person sees (see "Roles"):

- A member sees only their own person page and sessions. A member also sees the org totals. In an org of two people, these totals include the work of the other person.
- A lead sees all data, every person page included.
- An admin sees all data. Only local development allows anonymous admin access before setup.

Some numbers need a minimum sample, because a ratio or a correlation from few data points changes too much to be useful. These minimums count turns, labels, sessions, deliveries, hours or team weeks, never people. Below a minimum, a value still shows with a low confidence label. Only a verdict waits: the color of a change, an effect, a quadrant or a correlation.

- Turn classes and the attention flow: 50 human turns (`config :geared, :min_turns`), for the low confidence label. The labels use the same number of labels.
- Practices: 30 sessions and 10 delivered changes on each side of a comparison (a practice, a skill or an MCP server).
- Person numbers and the answers: a low confidence label marks a ratio from fewer than 10 deliveries, or for Leverage fewer than 10 human hours (`config :geared, :low_confidence`).
- Cost and quality chart: 10 deliveries for a full dot and its quadrant. A unit with fewer is a hollow dot.
- Changes: the verdict of Leverage and Cost comes from the effect by week, which needs 3 team weeks before and after the change. The other rows have no verdict.
- Change impact: 3 team weeks in each group and 2 comparison teams, else 3 calendar weeks before and after the change.

## What Geared stores

Geared stores only the OpenTelemetry attributes that it reads. The list is in `Geared.Ingest.Attributes`, with a comment for each key that names the code that reads it. Geared removes every other attribute before it writes a payload or a row, in resource, scope, log, metric point and exemplar attributes, and inside a `kvlistValue`. Examples of removed attributes are `prompt`, `prompt_text`, `response`, `arguments`, `tool_parameters`, `host.id`, `os.type`, `terminal.type`, `user.account_uuid` and `organization.id`.

- Geared keeps `host.name` from OpenTelemetry logs and metrics. The CLI sends the current host name and a random installation ID with each new hook. A new name does not change the ID. A new queue database creates a new ID.
- Data health groups CLI reports by installation ID and agent. It groups OpenTelemetry reports by host name and agent. Different machines can have the same name. The server does not use a name or ID for access control.
- Data health shows the latest device event time and server receipt time in UTC. The CLI reports its version and last delivery error code and time after it reconnects. The server deletes device summaries on the raw event schedule.
- The list keeps the person and the team: `user.email`, `user.account_id`, `user.id` and `team.name`. Geared uses `user.account_id` and `user.id` as the person when the agent sends no email.
- For an API error, Geared keeps only the status code (`status_code`, `http.response.status_code`). It removes the error message, because the message is free text. For a tool call, it keeps the error type, for example `ShellError`. For an MCP server connection, it keeps `status`, `server_name` and `error_code`, and removes the error message (`error`).
- A log body stays only when it is an event name, such as `claude_code.api_request`. Codex sends some log lines with free text as the body, and Geared removes that text.
- Geared reads the command prefix and the skill name from `arguments` and `tool_parameters` before it removes them. Only the result is stored (see "Claude Code").
- Outside the attributes, Geared keeps only the fields of the OTLP schema, for example `timeUnixNano`, `body`, `severityText` and `dataPoints`. It removes every other key at every level, for example an unknown key at the top of a JSON body. The list of fields is the protobuf schema in `Geared.Ingest.Protobuf`, so the JSON and the protobuf paths keep the same fields. A field keeps only a value of its type: a map under a text field is removed.
- The payload keeps some schema fields that Geared does not read, for example `description`, `unit`, `severityText`, `traceId` and `spanId`. These fields describe the telemetry and hold no prompt text.
- A hook body is not stored. A hook row keeps only fixed values (see the `events` table below).

Older versions of Geared stored all attributes except 7. Those rows keep the extra attributes until you remove them:

1. Run `mix geared.prune_attributes`. In a release, run `bin/geared rpc "Geared.Ingest.prune_stored()"`.
2. The task removes the attributes that are not on the list from `events`, `metric_points` and `otlp_payloads`, and the error message from `api_error` rows. It changes 10,000 rows at a time and prints the number of changed rows. A second run changes nothing.
3. The task rewrites most OpenTelemetry rows. Run it when the load is low, and run `VACUUM` on the three tables after it.


- `otlp_payloads`: every request body after the removal above. A parse error does not lose data, and new metrics can come from old payloads.
- `events`: one row for each log event or hook call, with a common `kind` for all agents.
  - From OpenTelemetry: `request`, `tool_result`, `tool_decision`, `prompt`, `api_error`, `session_start` and `skill` (a Claude Code `skill_activated` event, with the skill name).
  - From the hooks: `turn_start` (a prompt), `turn_end` (a Stop), `subagent_start`, `subagent_stop`, `session_config`, `tool_size`, `request` (OpenCode), `pull_request` (a link between a session and a pull request) and `commit` (a commit that an agent made).
  - Signal rows: `permission_mode` (a change of the Claude Code permission mode), `notification`, `permission_request`, `tool_failure`, `session_end`, `interrupt` and `agent_response` (Cursor). A signal row is not agent work. It does not change the times of turns, prompts, human time, session times or session counts. The turn rows read signal rows only for the features of the turn classes (see "Turn classes") and for the human segments: interrupts, the session end and the `idle_prompt` notification (see "Human hours").
  - `data` keeps the common keys. Claude Code rows also keep `prompt_id` (from `prompt.id`), so a request, a tool call or a decision joins to its prompt. A decision keeps `permission_mode`. A prompt keeps `command_name` and `command_source` when it runs a slash command. A Stop keeps its `prompt_id`. Rows that arrived before these keys existed have the values only in `attributes`.
  - A hook row keeps only fixed values: lengths, counts, flags, IDs and values from a short list, for example the permission mode, the turn ID, the paste ratio of a prompt and the type of a notification. Geared drops a value that is not in the list of its field. The exceptions are the skill list of a session start, which goes to `session_skills`, and the context sizes of a turn end or a session end, which go to `session_contexts`.
- `pull_requests`: one row for each linked pull request and each human pull request of the baseline (`author_kind`), with the title, state, times, line counts, commit SHAs, reviews, verification signals and issue keys from GitHub.
- `direct_deliveries`: one row for each agent commit that has no pull request 7 days after the commit. It is not a delivery. The row stops the sync from asking GitHub about the commit again.
- `deployments`, `delivery_production`, `pull_request_survival` and `config_groups`: tables of removed features. The migration `20261203000929` drops them, and the after-merge columns of `pull_requests` and `direct_deliveries`.
- `turn_labels`: the opt-in labels of the turn classes (see "Labels").
- `metric_points`: one row for each metric data point, histograms included, with a common `measure`: `lines_added`, `lines_removed`, `commits`, `pull_requests`, `edits_accepted`, `edits_rejected`, `agent_seconds` and `human_seconds`.
- `record_hash` on `events` and `metric_points`: a hash of each OpenTelemetry record as it arrived, with the attributes that Geared drops. An exporter sends a batch again after a timeout or a network error, also when Geared stored the first one. Geared skips a row whose hash it already has, so a batch that arrives twice adds its rows once. Rows from before this column have no hash.
- `session_contexts`: the context sizes of each session (`geared_context`), one row for each session. Each send has the totals of the session so far, so the latest send wins. A send with an older time does not replace a newer one.
- `session_skills`: the installed skills of each session start, one row for each session and skill list: the names, the scopes and the folder names (see "Skills"). The skill numbers read this narrow table, not the `session_config` rows of the large `events` table. The MCP server lists come from the `session_config` rows, through the index on the kind and the time of `events`.
- `session_facts`: the agent, the team, the person and the first time of each session, from its raw rows. Each insert of raw rows adds the facts of its sessions. The pages read the team and the person of a session from here, also after retention deleted its raw rows.

Production authenticates ingestion requests before it parses the body. See [ingestion limits](operations.md#control-ingestion) and [delivery guarantees](delivery-guarantees.md).

## Retention

By default, Geared keeps every raw row. An admin can set a limit in days on the settings page. The minimum is 32 days, because a budget alert needs the spend of the whole calendar month.

When a limit is set, Geared deletes old raw rows once an hour:

- `events`, `metric_points`, `session_skills` and `session_contexts` with a `time` before the limit, in batches of 10,000 rows.
- `otlp_payloads` that Geared received before the limit and that have no rows left.

Geared keeps these rows at every age:

- The `pull_request` and `commit` events. They link sessions to pull requests, and the GitHub sync reads them to know which pull requests an agent made.
- `pull_requests` and `direct_deliveries`.
- `session_facts`, so an old pull request keeps the team and the person of its session.

The pages read the raw rows. A range that starts before the limit shows only the rows after the limit, with the label of the full range. What each page can still show for a period before the limit:

- **Overview, person page and digest:** the merged changes, rework and rejected pull requests, by team. Human hours, spend, attention and work types are not there, so Leverage and Cost are not correct for that period. A change from the previous period shows only when the data covers the whole previous period, so a limit of 60 days or less hides the change of the 30-day range.
- **Outcomes:** the pull requests, the merge rate and the review numbers. The cost of a pull request and the spend by issue key are not there.
- **Delivery:** the pull requests. The sessions, the cost and the hook coverage are not there.
- **Changes:** a comparison reads up to 28 days before and 28 days after a change. A change that is older than the limit minus 28 days has only the pull request numbers.
- **People:** the supervision trend and the Leverage and Cost trend of a person read the last 8 weeks.
- **Usage, context and cost, skills, permission prompts and session pages:** nothing.

On the scale data (see "Scale"), a limit of 90 days deleted 6.6 M events and 160,000 metric points in 77 s. Postgres reuses the space of deleted rows for new rows, so the database file does not get smaller after the first delete. It stops growing when the deletes keep up with ingest. Run `VACUUM FULL` to make the file smaller. It locks the tables while it runs.
