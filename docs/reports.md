# Report reference

## Pages

Every page opens on the last 30 days. The practices and labels pages open on the last 90 days, because their statistics need many sessions or labels. The range row at the top of each page changes the window.

Each page in the navigation has the same order: the question as the title, one answer sentence with a freshness line, at most 3 charts, the findings of its area and one table. A test checks the answer line and the freshness line of each page (`test/geared_web/page_anatomy_test.exs`).

The long tables (sessions, waste, pull requests, people, spend, toolset and permissions) show 50 rows for each page, with the total count and page links at the bottom. The page, the sort and the direction are in the URL, so a link gives the same rows. "Export CSV" downloads all rows of the same query, with the same access rules and filters, from `/export/<table>`. The CSV has raw numbers, with the unit in the header, for example "Cost (USD)". "Copy as text" copies the rows of the page as a Markdown table.

The navigation has Home and Delivery at the top, then four groups.

- **Home (`/`):** what did the agents deliver, at what cost and human time? One answer sentence and the three totals: Delivered, Spend and Human time, each with its change. Under the totals: changes per human hour and cost per change, each with its base. Then the signals, the top 3 findings, the totals week by week, the numbers by team when teams exist, and the metrics table with "Copy as text".
- **Delivery (`/delivery`):** which agent changes merged? The delivered changes and the spend that never reached main. The path from session to merge, what happened to the agent pull requests, agent and human pull requests, verification signals and review load. One pull request table with an agent and a repository switch.

People:

- **Adoption (`/adoption`):** who uses the agents, and how? The active people per week, the adoption stages and one row for each person, with the stage and small bars for human time and delivered changes. Only a lead or an admin opens the page. A member goes to their own person page.
- **Attention (`/attention`):** where do people spend their time with the agents? The flow of the human hours (see "Attention flow"), the prompts and waits, and the agent work of each person.
- **Sessions (`/sessions`):** which sessions ran, and what did they cost? All sessions of the range, with filters for team, person, agent, mode and outcome. Each row links to the session, the person and the team. A member sees only their own sessions. Every drill link of the other pages opens this list with the same filters.

Cost:

- **Spend (`/spend`):** what do we spend, and do we stay in budget? The spend with its change and the forecast of the month. The spend by day or week, the budget of this month, the findings, and one table with a switch: by person (with the Unassigned row), by model (a model without a list price shows "not priced"), by repository, by agent, by issue key, by plan, and by team when teams exist. The CSV export follows the switch. By plan splits the spend by the subscription plan that Claude Code sends as `anthropic.plan`, for example `max`. A subscription has a fixed price, so its row is what the same requests cost on the API, not the bill. Use above the limits of a plan is extra usage at API rates, and no telemetry marks it. "No plan sent" has the other agents, the Claude Code sessions without a plan, and all sessions before 2 December 2026, when Geared started to store the attribute. A second switch shows the same table by month: the last 12 months as columns, with a total row. A link opens the sessions sorted by cost.
- **Context (`/context`):** what fills the context, and what does it cost? Context read again, context written, new input and output, split from the reported cost by list prices. The spend waterfall (see "Cost charts"), the cost per request by session age, what fills the context, and the savings estimates (see "Savings estimates").

Improve:

- **Practices (`/practices`):** which ways of working go with more delivered changes or a lower cost? Sessions with and without a practice, a skill or an MCP server, with one gate (30 sessions and 10 delivered changes on each side) and one 95% interval. Only admins and leads open the page.
- **Toolset (`/toolset`):** which skills, MCP servers and tools help, fail or cost too much? A kind switch for tools, MCP servers, skills, plugins and subagents. Each kind has one table, and all kinds except plugins have charts of the most failures or the most use and the highest cost (see "Skills", "MCP servers", "Plugins" and "Subagents").
- **Permissions (`/permissions`):** which tool calls wait for an approval by hand? The tools that people approve by hand, and allow rules that would remove those prompts. Each decision counts once: approved by hand, rejected by hand, rejected by a rule or allowed by a rule. A rule is the configuration or a hook. Stopping a tool call at the prompt (`user_abort`) is a reject by hand. Geared never suggests a rule for all Bash commands.
- **Changes (`/changes`):** did our change help? The changes that people marked, the numbers before and after the selected change, and its impact by week (see "Changes: before and after").

Workspace:

- **Setup (`/setup`):** the first token, the tokens of the person, the command for each agent, the first event, the configuration that keeps telemetry on, the hooks and the data that Geared received from each agent.
- **Data health (`/data-health`):** can we trust the numbers? The people who send OpenTelemetry and the hook, the hook coverage, and the signals of each person. Every empty card links here.
- **Settings (`/settings`):** the monthly budget and the Slack webhook of each team, the spend of the current month, a button that sends a test digest, and the paid seats of each agent. Only an admin can open it.
- **Admin (`/admin`):** people, roles, teams and ingest tokens. Only an admin can open it.

Drill pages have no entry of their own. The navigation shows them under their parent:

- **Person (`/people/:email`):** under Adoption. The answer, the adoption stage, the three totals of the person with their change, and changes per human hour and cost per change next to the median of everyone (of the team when teams exist). Then the practices, the findings, the weekly line and the rows. A member opens only their own person page. The header names who can open the page.
- **Session (`/sessions/:id`):** under Sessions. The anatomy of the session (see "Session anatomy"), then its prompts, model requests, tool calls, decisions and errors, with a running cost.
- **Tool failures (`/tool-failures`):** under Toolset. The failed calls of one tool or MCP server, by error kind.
- **Waste (`/waste`):** under Context. The sessions behind one waste step of the spend waterfall, with the waste of each session.
- **Labels (`/labels`):** under Attention. The opt-in labels of your own turns, and the agreement of the labels with the rules by class (see "Labels").
- **First admin (`/first-admin/<code>`):** adds the first admin with the private code from the setup command. It gives 404 after the first person exists.

Old links still work: `/review` opens Home, `/usage` opens Spend, `/people` opens Adoption, `/outcomes` opens Delivery, `/drivers` and `/configs` open Practices, `/mcp` and `/skills` open Toolset, and `/health` opens Data health.

## Metric labels

- Cost on a subscription plan is the API-equivalent price, not money spent.
- The dashboard shows a change from the previous period only when the data covers the whole previous period.
- Lines of code are volume, not value.
- Edit accept rate is a signal of tool quality, not of productivity.
- Claude Code reports human and agent time. Codex reports agent turn time only.
