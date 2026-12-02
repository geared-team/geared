# Geared product vision

Status: proposal, Nov 29, 2026. It replaces no other document. `docs/plan.md` lists features. `docs/design/ux-fixes.md` gives the rules for each screen. This document says what the product is for, so that we can decide which features and screens belong in it.

## The vision

**Geared tells an engineering organization if its coding agents pay off, and what to change next.**

Teams adopt Claude Code, Codex and other agents fast. The spend grows every month. The vendor consoles show activity: sessions, tokens, lines and seats. Activity is volume, not value. A leader cannot answer the real questions from activity:

- Do the agents give us more delivered work for the time of our people?
- What does each delivered change cost?
- Where do we act first?

Geared answers these questions on the servers of the customer, with data that stays there.

## The model: three totals

Geared shows three totals first. Every screen explains one of them or helps to change one of them. DORA did the same for delivery with four keys.

| Number | Question | Definition (registry name) | Needs |
|---|---|---|---|
| **Delivered** | What did the agents ship? | Merged agent pull requests (`deliveries`) | GitHub access or the hook |
| **Spend** | What did it cost? | Cost of all model requests at API list price (`spend`) | OpenTelemetry |
| **Human time** | How much time of our people did it take? | Time people spent with agents, counted once when two sessions run at the same time (`human_hours`) | OpenTelemetry |

**Totals first, ratios second.** A total has a value for a team of any size and from the first day. Two of the three need only OpenTelemetry. A total does not jump when its base is small, and totals add up from a person to the org. A ratio has no value when its base is 0, and a reader cannot see which part of a ratio moved.

**The ratios are the verdict, on the second line.** Under the totals, Home shows the ratios that answer "do the agents pay off?": cost per delivered change (`cost_per_change`) and delivered changes per human hour (`leverage`). Each ratio shows with its base, for example "$9,224 for 42 changes". The answer sentence joins them: "Agents delivered 42 changes for $9,224 and 61 hours of your people. That is $220 for each change."

**Spend is a shadow price for flat seats.** Geared prices tokens at the API list price. A team on flat seats pays a different amount, so the Spend card says "at API list price".

**Totals grow with adoption.** A bigger month shows more output and more spend. For one org that compares itself with the period before, this is correct: growth in adoption is a signal. Comparisons between people use the ratios, on the person page.

## The grain: the org and its people

Geared reports at two grains: the whole org and each person. Teams are optional and off by default.

- **No upkeep.** A person belongs to the org through the data that they send. Nobody keeps a list of teams up to date. Team lists drift, as GitHub teams do in most companies.
- **Teams are an option.** The team filter and the team breakdowns show only after an admin creates a team on the admin page or adds a person to a team (`Geared.Accounts.teams?/0`). A team that the old setup page made does not count. Teams never turn on by themselves from the team names in the data. While teams are off, the admin page lists the team names in the data. Each name shows its number of people and the date it was last seen. One click creates a team for each name. A team gets every session that carries its name, so nobody adds people to it. An org that keeps teams current gets them, and an org that does not loses nothing.
- **Access does not depend on teams.** Admins and leads see every person. A member sees the org totals and their own page, and their page says who can see it.

**Adoption explains the totals.** A person who does not use agents adds no delivered work and no human time. So adoption (who uses agents, how often, with which practices) explains the totals. It is not a fourth number.

## The loop: see, explain, act, prove

Each visit follows one loop. The product has a place for each step and nothing else.

1. **See:** did one of the three totals move? The home page answers in one view.
2. **Explain:** why did it move? Break the number down by team, person, practice, tool and cost part.
3. **Act:** what do we change? A finding names one change, with the numbers behind it and a link to the rows.
4. **Prove:** did the change help? Mark the change and compare before and after.

Under the loop is **trust**: each number says what data it uses, how fresh the data is and how large the sample is.

## Who uses Geared

All readers enter through the same three totals. They differ in the grain and in the step of the loop where they spend their time.

| Reader | Main number | Main step | What they need |
|---|---|---|---|
| Engineering manager or director (the buyer) | All three and the ratios, for the org and by person | See, then act | A weekly answer and the top 3 changes |
| Manager who drives adoption | Human time and Delivered, by person | Explain | Who uses agents, how, and who can help others |
| FinOps | Spend and cost per change | See | Spend against budget, allocation to people, models and repositories, the forecast |
| Platform or internal tools engineer | Spend and Human time, by tool | Act, then prove | Which tools, permissions and settings slow agents or cost too much |
| Developer | Their own totals and ratios | Explain | Their own page, compared with the median of everyone (of their team when teams are on), private by default |

## Product rules

These rules decide what goes into the product. A screen that breaks a rule changes or goes.

1. **Three totals first.** A chart ships only when it explains a move in Delivered, Spend or Human time, or when it leads to an action. A chart that does neither becomes a table column, a drill page or nothing.
2. **One question per page, one page per question.** The title of a page is its question. When two pages answer the same question, they become one page.
3. **Answer, then evidence.** A page opens with its answer: one sentence with the number, its change and its base. The breakdown comes next, then the rows.
4. **No dead ends.** Every page ends in an action (the findings of its area) or in rows (a drill with the same filters). A chart without a next step is decoration.
5. **Fewer, deeper pages.** The navigation has at most 12 pages, not counted the Workspace pages. Detail lives in drill pages that keep the filters, not in more top-level pages.
6. **One definition per metric.** Every number comes from `GearedWeb.Metrics`, so two pages never show two values for one metric.
7. **Show the data, gate the verdict.** Values always show, for a team of any size. Only colors, effects, ranks and alerts wait for evidence.
8. **Coaching, not surveillance.** A person sees their own page and who can see it. Admins and leads see every person. Nobody gets a ranking or a score of people.
9. **No upkeep to get value.** Every page works with the data that the agents send and no list that a person must maintain. Teams, budgets per team and named groups are options on top.
10. **Plain words, simple charts.** Labels say what a number is in plain words ("Delivered per human hour", not "Leverage"). A chart is a number, a bar or a line that a reader understands in a few seconds. Maps, waterfalls, flows and scatter plots need a strong reason, and a plain table is often better. A note longer than two sentences goes behind a "How is this counted?" detail.
11. **Only real telemetry.** Geared shows only the data that agents send. The product has no sample data. The demo seed is a development tool.

## What Geared is not

- **Not a usage meter.** The vendor consoles count tokens and seats. Geared shows tokens only where they explain Spend.
- **Not a leaderboard.** No page ranks people.
- **Not a BI tool.** Geared does not offer custom charts. It answers fixed questions well, and it exports rows for other tools.
- **Not a lines-of-code counter.** Lines are volume. Geared counts delivered changes and whether they last.

## Information architecture

The navigation follows the loop. Today it has 20 pages and about 120 cards. The target is 10 pages and about 60 cards.

| Group | Page | Question | Made from |
|---|---|---|---|
| | **Home** | What did the agents deliver, at what cost and human time? | Overview and Review |
| | **Delivery** | Which agent changes merged? | Delivery and Outcomes |
| **People** | Adoption | Who uses the agents, and how? | People |
| | Attention | Where do people spend their time with the agents? | Attention flow, prompts and waits, and the agent work of each person |
| | Sessions | Which sessions ran, and what did they cost? | Sessions (the list behind every drill) |
| **Cost** | Spend | What do we spend, and do we stay in budget? | Usage (spend part), money cards from Overview |
| | Context | What fills the context, and what does it cost? | Context |
| **Improve** | Practices | Which ways of working go with more delivered changes or a lower cost? | Session comparisons, skill impact |
| | Toolset | Which skills, MCP servers and tools help, fail or cost too much? | MCP, Skills (use and cost), tool failures |
| | Permissions | Which tool calls wait for an approval by hand? | Permissions, edit decisions from Usage |
| | Changes | Did our change help? | Changes |
| **Workspace** | Setup, Data health, Settings, Admin | | Setup, Health, Settings, Admin |

The group names are plain nouns. A group is not named after one of its pages, and a group with one page becomes a top entry (Delivery).

Drill pages are not in the navigation as pages of their own. The sidebar tree shows them under their parent when the reader is on them: a person under Adoption, a session under its list, tool failures under Toolset, waste under Spend, turn labels under Attention.

## Page anatomy

Every page has the same order, so a reader learns one layout.

1. **Question.** The title.
2. **Answer.** One sentence with the headline number, its change and its base, from the registry. Example: "Spend was $9,224 in the last 30 days, 12% more than the 30 days before. The forecast for November is $11,800, inside the budget of $12,000."
3. **Breakdown.** At most 3 charts. Each chart says which number it explains: by person, over time or by driver. A breakdown by team shows only when teams exist.
4. **What to do.** The findings of this area, from the same rules as the home page.
5. **Rows.** One table with paging, export and drill links.
6. **Freshness.** One line under the answer for the whole page. A card has its own line only when its source differs from the rest of the page.

## Decisions, page by page

| Page today | Cards | Decision |
|---|---|---|
| Overview | 9 | Done (Nov 29, 2026): Home at `/`. It opens with the question, one sentence with the overall answer (`GearedWeb.Answers.overall/2`), the three numbers with their change, base counts and low confidence label, and one freshness line. Next (Nov 30, 2026): the cards change from Leverage, Cost and Slip to the totals Delivered, Spend and Human time, with the ratios on a second line. Then signals, focus (the top 3 findings and a link to all), the Leverage map with one dot for each person, the three numbers week by week, and By team only when an admin made teams (`Geared.Accounts.teams?/0`). The cost waterfall and the money flow moved to `/usage` until Spend exists. Human attention, work types and session modes moved to `/attention`. A member sees only their own dot on the map. Done (Dec 1, 2026): the person map and the metrics table went. Home shows the three totals, signals, focus, week by week, and By team when teams are on. |
| Review | 3 | Done (Nov 29, 2026): merged into Home. Signals and focus are sections of Home. The metrics table is the rows of Home, for the range or for 3 calendar months (`view=month`). Copy as text copies the answer, the signals, the focus and the table of the view. `/review` redirects to `/` with its query, and opens 7 days when the link has no range. The alert signals load once for each visit, not after each ingest. Done (Dec 1, 2026): the metrics table and the 3 months view went from Home. Copy as text keeps the metrics of the window. |
| Usage | 19 | Done (Nov 30, 2026): Spend at `/spend`, and `/usage` redirects. It answers with the spend, its change and the forecast against the budget. Spend by day or week as bars, the budget this month, spend by person with the Unassigned row as the main table (admins and leads), the budget by month, spend by team when teams exist, models with the unpriced mark, the costliest sessions and the seats. The waterfall became a table of steps on Context. The money flow, the tiles and the recent sessions went. Tool errors moved to Toolset. The cost split by repository and agent is back as a table with a switch and the Unassigned row. Spend by issue moved in from Delivery. Done (Nov 30, 2026): one table with a switch: by person with the Unassigned row, by model with the unpriced mark, by repository, by agent, by issue, and by team when teams exist. The export follows the switch. The costliest sessions card went, and a link opens `/sessions?sort=cost`. Done (Dec 1, 2026): the page shows four cards: spend by day or week, the budget this month, What to change and the table. The table has a "Total | By month" switch. The budget and actual by month and the seats went. The budget alerts stay on the settings page. The paid seats form went on Dec 1, 2026. |
| People | 14 | Done (Nov 30, 2026): Adoption at `/adoption`, and `/people` redirects. Person pages keep `/people/:person`. The person map became small bars in the person table, which also shows the stage. The session loom, the second people table, the agent fleet view and the parallel sessions chart went. Turn classes and supervision load moved to Attention, seats to Spend. The seats card went on Dec 1, 2026. |
| Attention | 2 | Done (Dec 1, 2026): the page shows three cards. Human hours is the flow of the human hours, with the measured permission wait in its notes. Prompts and waits counts the prompts, the approvals by hand and the waits of the agent for a reply and for a permission decision. Agent work of each person is the table, with the CSV export. The weekday and hour heatmap, the interactive and autonomous sessions, the work types, the prompt types and the active time went. The escape rate by relay share is on Practices. Dec 2, 2026: the escape rate went (see Decisions). |
| Context | 6 | Keeps its cards. The skills card goes to Toolset. Receives the token tiles. Done (Dec 1, 2026): Context shows the spend by token type, What to change with the savings estimates as rows, and what fills the context. The spend by outcome, the cost per request by session age and the main thread, subagents and overhead went. The waste drill is now under Spend. |
| Delivery and Outcomes | 9 and 13 | Become one Delivery page: the path from session to production, deliveries and production, code survival, verification signals, agent and human pull requests, review load, and one pull request table with an agent and repository switch. Spend by issue goes to Spend. Hook coverage goes to Data health and shows inline only when it is low. Done (Dec 1, 2026): the bars of what happened to the agent pull requests, the code kept by days, the tests, CI and reviews card and the review load went. Delivery shows the path from session to production, What to do, the deliveries by repository, agent and human pull requests, and the pull request table. Dec 2, 2026: production, code survival and the reverted or failed count went. The path ends at the merge. |
| Drivers, Configs, skill impact | 3, 2, 1 | Done (Nov 30, 2026): Practices at `/practices`, for admins and leads. One comparison of sessions with and without a practice or a named configuration group, with one gate (30 sessions and 10 deliveries on each side) and one 95% interval. The answer names the clearest difference. `/drivers` and `/configs` redirect with their query. Each skill that sessions ran is one more comparison with the same gate and interval. The answer uses plain words, with the interval behind "How sure is this?". Done (Dec 1, 2026): Practices shows the answer, the difference of each comparison from the sessions without it, the findings and one table of all comparisons. The relay card and the weeks card went. The configuration groups card went: one line links to `/practices/configurations`, which shows what each configuration holds and what changed, and where an admin names configuration groups. Dec 2, 2026: that page and the configuration groups went. |
| MCP, Skills, tool failures | 2, 6, 1 | Done (Nov 30, 2026): Toolset at `/toolset`. It answers with the tool with the most failures and the failures of all tools. A kind switch shows tools, MCP servers or skills, each with bars of the most failures or of use, bars of the highest cost and one table. A failure count opens the tool failures drill with the same filters. `/mcp` and `/skills` redirect with their query and kind. The adoption grid, Lifecycle and Skills of each person went. Tool errors and the skill text card moved in. Skill impact moved to Practices |
| Permissions | 5 | Keeps its cards and receives edit decisions. |
| Changes | 5 | Stays. Done (Nov 30, 2026): Changes opens with an answer and a freshness line. |
| Health | 2 | Done (Nov 30, 2026): Data health at `/data-health` in Workspace, and `/health` redirects. It answers "Can we trust the numbers?" with the people who send OpenTelemetry and the hook and the age of the newest event. Cards: the people who send each signal, the hook coverage (the same source as Delivery and its finding) and the signals of each person. Every empty card links to it |
| Admin and Setup | 4 and 3 | Done (Nov 30, 2026): one ingest token for the org is the default, made on Setup without a team name. The admin page lists people first. Teams are an optional section. An admin can remove a team, and its tokens keep working without a team. |
| Labels | 2 | Done (Nov 30, 2026): a drill page of Attention at `/labels`, with no nav entry. The tree shows it under Attention |
| Person page | 8 | Done (Dec 1, 2026): it opens with the answer, the stage and the three totals with their change and "N of M reverted or failed". The "Show outcomes" switch (`outcomes=1`, as on Adoption) adds changes per human hour and cost per change next to the median of everyone (of the team when teams are on), and the practices against the same median. Then the findings, one line that counts the changes for the person and links to the newest one, Skills, Where the person gets stuck and Recent sessions. 1 chart, 2 with the switch, no rank. The 8-week ratio chart, Agent pull requests, Agent profile and Agent work by week went. "Copy as text" has the ratios only with the switch. The own page links to Labels. Dec 2, 2026: the "N of M reverted or failed" line went. |

## How we know it works

- A manager answers "what did the agents deliver, at what cost and human time, and what do we change?" from Home in under one minute, without a scroll past the findings.
- Each page passes the anatomy above. Done (Nov 30, 2026): `test/geared_web/page_anatomy_test.exs` reads the pages from `GearedWeb.Layouts.answer_paths/1`, which is every page in the navigation without the Workspace forms Setup, Settings and Admin. It checks `#answer-text`, `#freshness` and the old names Leverage, Slip and Escape rate. Since Dec 1, 2026, it also checks the drill pages /waste, /tool-failures, a session page and a person page, and the jargon words that the persona review found, such as Steering, Relaying and Fingerprint.
- The navigation has 12 pages or fewer. The cards drop from about 120 to about 60.
- The metric agreement test covers Home, Adoption, Spend, Delivery and Permissions.
- A persona review (`.claude/skills/persona-review`) after the change finds no page that a persona calls "just charts".

## Open questions

1. Does the adoption manager need Adoption as its own group, or is it correct under People?

## Decisions

- Nov 29, 2026: teams are optional and off by default. Pages report for the org and by person. Admins and leads see every person. A member sees the org totals and their own page.
- Nov 30, 2026: Home leads with three totals: Delivered (with the escaped count), Spend and Human time. The ratios Leverage, cost per change and escape rate move to a second line with their bases. Totals have a value from the first day, do not jump on small bases and add up from a person to the org.
- Nov 30, 2026: people first is built. Teams turn on only when an admin creates a team or adds a person to a team. Every role reads the org totals. Admins and leads see every person and every session. A member sees their own person page and no session or name of another person.
- Nov 30, 2026: Practices stays for admins and leads, as Drivers was.
- Nov 30, 2026: the nav groups are People, Cost, Improve and Workspace, with Home and Delivery as top entries. The groups are not named after the three totals, because a page and its group then have the same name.
- Nov 30, 2026: the sample data feature is removed. A migration deletes the sample rows that an install loaded and keeps all other rows.
- Nov 30, 2026: the weekly digest leads with the three totals and their change, then the ratios on one line, then the top 3 findings, from the same cells as Home. Without teams, alerts and signals are for the org, and old team names do not split them.
- Dec 1, 2026: teams stay off until an admin turns them on. The admin page shows the team names in the data, and one click creates a team for each name. Leads and members see every team.
- Dec 1, 2026: Home Focus, Copy as text and the digest show the best finding of each kind, at most one of each kind (`Geared.Analytics.Trim.focus/1`). Geared puts no money value on human time, so time findings rank in minutes (allow rules by the measured wait they remove, tool failures by count) and cost findings in dollars, and Focus takes them in turn. The digest window ends at the newest event, as on Home, and starts with "No data since" when the data stops.
- Dec 1, 2026: every window ends at the newest event. When the newest event is more than two days old, the answer starts with "No data since". Geared has no money value for human time: human time stays in hours.
- Dec 2, 2026: Geared stops tracking what happens after the merge. Line survival, revert detection, the checks on the merge commit, deployments and production are gone, and with them the reverted or failed metric (`escape_rate`, `escaped`) and the code kept. Waste is now the spend of code sessions with no commit and of closed pull requests: "Spend that never reached main". A commit with no pull request after 7 days goes into `direct_deliveries`.
- Dec 2, 2026: the shared configurations page (`/practices/configurations`) and the configuration groups are gone. Practices compares practices and skills. Old links to `/practices/configurations` go to `/practices`. The `session_config` rows stay for Data health, the rollout reach of Changes, the session page and the toolset.
