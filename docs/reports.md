# Report reference

## Pages

Every page opens on the last 30 days. The practices and labels pages open on the last 90 days, because their statistics need many sessions or labels. The range row at the top of each page changes the window.

Each page in the navigation has the same order: the question as the title, one answer sentence with a freshness line, at most 3 charts, the findings of its area and one table. A test checks the answer line and the freshness line of each page (`test/geared_web/page_anatomy_test.exs`).

The long tables (sessions, waste, pull requests, people, spend, toolset and permissions) show 50 rows for each page, with the total count and page links at the bottom. The page, the sort and the direction are in the URL, so a link gives the same rows. "Export CSV" downloads all rows of the same query, with the same access rules and filters, from `/export/<table>`. The CSV has raw numbers, with the unit in the header, for example "Cost (USD)". "Copy as text" copies the rows of the page as a Markdown table.

The navigation has Home and Delivery at the top, then four groups.

- **Home (`/`):** what did the agents deliver, at what cost and human time? One answer sentence and the three totals: Delivered, Token cost and Human time, each with its change. Under the totals: changes per human hour and cost per change, each with its base. Then the signals, the top 3 findings, the totals week by week, the numbers by team when teams exist, and the metrics table with "Copy as text".
- **Delivery (`/delivery`):** which agent changes merged? The delivered changes and the estimated token cost of sessions without a merge. The path from session to merge, what happened to the agent pull requests, agent and human pull requests, verification signals and review load. One pull request table with an agent and a repository switch.

People:

- **Adoption (`/adoption`):** who uses the agents, and how? The active people per week, the adoption stages and one row for each person, with the stage and small bars for human time and delivered changes. Only a lead or an admin opens the page. A member goes to their own person page.
- **Attention (`/attention`):** where do people spend their time with the agents? The flow of the human hours (see "Attention flow"), the prompts and waits, and the agent work of each person.
- **Sessions (`/sessions`):** which sessions ran, and what did they cost? All sessions of the range, with filters for team, person, agent, mode and outcome. Each row links to the session, the person and the team. A member sees only their own sessions. Every drill link of the other pages opens this list with the same filters.

Cost:

- **Token cost (`/spend`)** compares the estimated cost of tokens with the budget. Filter by date, team or agent. Group the table by person, team, model, repository, agent, issue or plan. Export the table or download the daily cost lines for a spreadsheet.
- **Speed and cache (`/spend/usage`)** shows the extra cost of faster modes and the net savings from caching. It uses retained model requests. Older summaries can cover a longer period.
- **Enterprise spend (`/spend/providers`)** shows Claude Code costs in USD and ChatGPT workspace usage in USD or credits. The ChatGPT total includes products beyond Codex. Only admins can open this page. See [provider setup](operations.md#connect-a-cost-report).
- **Context (`/context`):** what fills the context, and what does it cost? Context read again, context written, new input and output, split from the reported cost by list prices. The token cost waterfall (see "Cost charts"), the cost per request by session age, what fills the context, and the savings estimates (see "Savings estimates").

Improve:

- **Practices (`/practices`):** which ways of working go with more delivered changes or a lower cost? Sessions with and without a practice, a skill or an MCP server, with one gate (30 sessions and 10 delivered changes on each side) and one 95% interval. Only admins and leads open the page.
- **Toolset (`/toolset`):** which skills, MCP servers and tools help, fail or cost too much? A kind switch for tools, MCP servers, skills, plugins and subagents. Each kind has one table, and all kinds except plugins have charts of the most failures or the most use and the highest cost (see "Skills", "MCP servers", "Plugins" and "Subagents").
- **Permissions (`/permissions`):** which tool calls wait for an approval by hand? The tools that people approve by hand, and allow rules that would remove those prompts. Each decision counts once: approved by hand, rejected by hand, rejected by a rule or allowed by a rule. A rule is the configuration or a hook. Stopping a tool call at the prompt (`user_abort`) is a reject by hand. Geared never suggests a rule for all Bash commands.
- **Changes (`/changes`):** did our change help? The changes that people marked, the numbers before and after the selected change, and its impact by week (see "Changes: before and after").

Workspace:

- **Setup (`/setup`):** the first token, the tokens of the person, the command for each agent, the first event, the configuration that keeps telemetry on, the hooks and the data that Geared received from each agent.
- **Data health (`/data-health`):** can we trust the numbers? The people who send OpenTelemetry and the hook, the hook coverage, and the signals of each person. Every empty card links here.
- **Settings (`/settings`):** the monthly budget and the Slack webhook of each team, the estimated token cost for the current month, a button that sends a test digest, and the paid seats of each agent. Only an admin can open it.
- **Admin (`/admin`):** people, roles, teams and ingest tokens. Only an admin can open it.

Drill pages have no entry of their own. The navigation shows them under their parent:

- **Person (`/people/:email`):** under Adoption. The answer, the adoption stage, the three totals of the person with their change, and changes per human hour and cost per change next to the median of everyone (of the team when teams exist). Then the practices, the findings, the weekly line and the rows. A member opens only their own person page. The header names who can open the page.
- **Session (`/sessions/:id`):** under Sessions. The anatomy of the session (see "Session anatomy"), then its prompts, model requests, tool calls, decisions and errors, with a running cost.
- **Tool failures (`/tool-failures`):** under Toolset. The failed calls of one tool or MCP server, by error kind.
- **Waste (`/waste`):** under Context. The sessions behind one waste step of the token cost waterfall, with the waste of each session.
- **Labels (`/labels`):** under Attention. The opt-in labels of your own turns, and the agreement of the labels with the rules by class (see "Labels").
- **First admin (`/first-admin/<code>`):** adds the first admin with the private code from the setup command. It gives 404 after the first person exists.

Old links still work: `/review` opens Home, `/usage` opens Token cost, `/people` opens Adoption, `/outcomes` opens Delivery, `/drivers` and `/configs` open Practices, `/mcp` and `/skills` open Toolset, and `/health` opens Data health.

## Metric labels

- Token cost uses a positive agent estimate or public API prices. The forecast, budget and cost per merge use this metric. Geared keeps [enterprise reports](operations.md#read-the-enterprise-report) separate.
- Token coverage counts tokens in requests with a known cost. Geared shows unknown coverage when expired requests prevent an exact count.
- Speed comparisons use list prices for the same model, context length and tokens. Geared excludes requests without a known speed or matching prices.
- Cache savings equal the discount on reads minus the extra cost of writes. Each comparison uses uncached input at the same speed and context length.
- Telemetry coverage counts requests with a model, a speed, a session plan or a price. Cache duration coverage counts write tokens because a request can use two durations.
- The dashboard shows a change from the previous period only when the data covers the whole previous period.
- Lines of code are volume, not value.
- Edit accept rate is a signal of tool quality, not of productivity.
- Claude Code reports human and agent time. Codex reports agent turn time only.
