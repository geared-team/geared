# UX fixes from the persona review

This design turns the persona review (Nov 27, 2026) and the research in `reports/Analytics UX fixes for Geared.md` into one plan. Every fix follows two rules, so the fixes do not conflict.

## The two rules

1. **Show the data, gate the verdict.** Values, counts and intervals always show, for a team of any size. Only the verdict layer waits for evidence: the color of a change, an effect number, a rank, an alert, a forecast. A gate must be one that any team can pass with time or adoption. A gate never counts people.
2. **Protect people with access, not with suppression.** Each person sees their own page and who can see it. A lead sees only their teams. A member sees their teams' numbers and their own page. On a small team a team number can show one colleague's work, and the team pages do not claim anonymity.

## Shared building blocks

Build these once and use them on every page. A page fix that does not use them is a new inconsistency.

### Metric registry

One module (`GearedWeb.Metrics`) defines each metric once: its name, its base (the denominator in words), its unit, its formatter, its direction (higher is better, lower is better, or neutral), whether it is a rate, and its sample count. Every label, tooltip, table header, digest line and CSV header reads the registry.

- The label carries the base: "Leverage: deliveries of interactive sessions per human hour", "Escape rate of merged pull requests", "Token cost per delivered change (API list price)".
- Ratios per hour use 2 decimals, from unrounded values, with one formatter. A value under 0.01 shows as "<0.01", never "0.00".
- A ratio whose base is 0 shows "–", never a number. For example the solo Cost card shows "–" per change with 0 deliveries, and the total spend in the sentence.
- Money uses 2 decimals.
- Two metrics with close names get different names. "Cost per change" (all spend / deliveries) and "cost per merged pull request" are two registry entries with their bases in the label.
- "Approvals by hand" shows 9 on `/attention` and 253 on `/permissions` (mid), 13 and 5,688 (large). A permission prompt happens inside a turn, so the two counts must be close. The turn table counts a decision only inside a turn that starts with a human prompt, so decisions in sessions without turn data or before the first prompt drop out. Find the cause against the real capture fixtures first (seed data or a join), then show one count from one source on every page.
- Start the registry with the metrics that contradicted each other: approvals by hand, deliveries (interactive and all), Leverage, cost per change, escape rate, spend total, pull requests, agent time. Add other metrics as pages move to it.

### Change from the previous period

One component shows a value and its change. It runs the interval only on the headline answers (overview, person page, digest). Tables with many rows, such as the people table, use only the count gate, because an interval per cell is too slow and too noisy. Bench the overview on the large server before and after.

- The value and its counts always show, for example "0.18 per h, 24 deliveries in 103 h".
- A rate changes in percentage points ("↓ 1.4 pts"). A count or money changes in percent.
- Color means judgment, not direction, and comes from the registry direction: green better, red worse. A neutral metric has no color.
- The change is gray and says "within noise" when its bootstrap interval includes 0, or when either period has fewer than 10 events of the metric's base (deliveries for Leverage, Cost and Slip). It still shows the number. The bootstrap resamples days of the period (each day keeps its deliveries, hours and spend together), 1,000 samples, 95% interval.
- The before and after table on `/changes` follows the same rule: a cell has color only when its interval excludes 0.
- Color is never the only signal: the text says "better", "worse" or "within noise".

### Low confidence label

A value with fewer than 10 events in its base gets a "low confidence" label with the count. This replaces the star. The threshold lives in the registry and is versioned.

### Freshness

Each card that uses pull request data shows "Pull requests synced 12 min ago", from the newest `synced_at`. Session data shows "Data until 14:05" from the newest event. A page shows one line when all its cards share a source. A card shows its own line when its source differs. Data older than twice its expected interval shows a warning.

### Drill rule

Every count, bar, flow node and table cell links to the rows behind it. The link carries the page filters (range, team, person, agent) plus the clicked dimension. The target is a list page with a URL, not a modal, so it can be sorted, paged, exported and shared.

- List pages: sessions (`/sessions` with filters), pull requests (`/outcomes` table with filters), people (`/people`).
- Every row links to its person, team, session and pull request, and back.
- Active filters show as chips with a remove button.

### Tables and export

- Tables page on the server, 50 rows by default, with a default sort and the total count. Sorting is server-side.
- Each table has "Export CSV" (all rows of the same query, with the row count on the button) and "Copy as text" (Markdown) where a table goes into a document.
- Exports match the screen totals, including the Unassigned row and the unpriced mark.

### Navigation

- Home is a leaf above the groups, with its own icon in the collapsed sidebar (`@nav_top`). Group the other pages by job: Outcomes (Delivery, Outcomes, Changes), People (People, Sessions, Attention, Skills), Cost (Usage, Context), Tooling (Permissions, Configs, MCP, Health, Drivers) and Workspace (Setup, Settings, Admin). New jobs get an entry (Health). Drill pages do not.
- The owner decided on a vertical sidebar on Nov 27, because it fits a data-driven app better than a top bar. `GearedWeb.Layouts.app/1` renders it from `@nav_top`, `nav_groups/1` and `nav_tail/1`. These three are the one list of the pages. A group without an icon in `@group_icons` gets a default icon.
- The sidebar is a tree. Each group is a branch: a button with a chevron, `aria-expanded` and `aria-controls`, and a list of its pages. Each page is a leaf, indented under its group with a thin guide line. The tree renders any list of groups, also a group with one page.
- A click on a branch opens or closes it in place. The browser keeps the closed branches in `localStorage` (`geared:tree`). New branches are open. The head script of `root.html.heex` copies the closed branches to the `data-nav-closed` attribute of the root before the first paint, and the layout has one style rule for each branch. So a closed branch does not show for a moment on load.
- The branch of the current page is always open, and its chevron does nothing. The current leaf has `aria-current="page"`, and its branch button has `aria-current="true"`. Pages without a range name their path with `current_path`.
- The tree shows a drill page as a child of the page above it, with a short label: `/people/ana@acme.dev` under People as "ana", `/sessions/<id>` under Sessions with the first 8 characters of the id, `/tool-failures` under MCP, `/waste` under Usage and `/labels` under Attention. A path below a page is a child of that page. The other drill pages are in `@drill_parents`, next to `nav_groups/1`. A drill page whose parent is not in the navigation of the viewer has no child.
- Drivers shows to admins and leads. Settings and Admin show to admins.
- From 1280 px, the sidebar is open by default. From 1024 px to 1279 px, it shows only the icons by default, because the page grids need the width. The viewer can collapse or expand it at any width from 1024 px. The browser keeps that choice in `localStorage` (`geared:sidebar`). The head script of `root.html.heex` applies the choice before the first paint, so the page does not show the wrong width.
- In the collapsed sidebar, each group is one icon with its name as a tooltip on hover and on keyboard focus. A click on a group icon opens the sidebar and that branch. The account icon and the search icon also open the sidebar. The browser does not keep this choice: the sidebar collapses again when the viewer follows a link. Every link is reachable by keyboard through the group icons.
- Below 1024 px, a menu button opens the same sidebar as a drawer. Escape, a click outside the drawer, the close button and a link close it. While the drawer is open, the page is inert. The focus goes to the close button, and it goes back to the menu button when the drawer closes.
- "Find a page" filters the leaves by name in the browser and opens the branches that have a match. When the text clears, the branches are as the viewer left them. The `/` key moves the focus to it. Enter opens the first match, and Escape clears the text.
- The range row stays above the page content, sticky on scroll. Its parts show by the width of the row (container queries), not by the width of the screen.

## Thresholds (versioned)

No source sets these. They live in config with a version, so a later change does not rewrite old data.

| Threshold | Value | Used by |
|---|---|---|
| Low confidence | fewer than 10 base events (deliveries, or 10 human hours for Leverage) | values, changes, person numbers |
| Adoption stages, 28-day window | Not started (on the roster, never active), Tried (1 active day), Occasional (2 to 7), Regular (8 to 15), Daily (16 or more), Lapsed (active in the previous 28 days, not in these 28) | people, person page, digest |
| Reach gate for a change effect | 50% of the active people of the teams with the change used the rolled-out thing | changes |

## The default range

Every page opens on the last 30 days, except the pages whose window is structural: `/drivers` and `/labels` open on 90 days, because their statistics need team weeks or labels. This replaces the per-page defaults (usage 7 days, person page 14 days). A page that needs more history says how many more weeks it needs and links to a longer range.

## Sample minimums that remain

The minimum group is gone. These minimums count samples, not people, and remain. Rule 1 allows a minimum only on a verdict. The rows marked "data" hide data today, which breaks rule 1, so Wave 1 changes them to show the data with a low confidence label.

| Minimum | Value | Hides | Wave 1 |
|---|---|---|---|
| Attention flow | 50 human turns | data: the whole flow | show with label |
| Turn classes, per team cell | 50 human turns | data: the cell | show with label |
| Turn practices in drivers (plan share, relay share, prompt length) | 50 human turns per team week | verdict input | keep |
| Labels per class | 50 labels | verdict: agreement | keep, show the counts |
| Slip by relay share | 50 turns per band, all bands or none | data: every band | each band stands alone, with label |
| Skill impact | 30 sessions and 10 deliveries per side | verdict: the effect | keep, show the counts |
| Practice drivers | 30 team weeks per cell, 20 for a trend | verdict: correlation | keep, say how many more weeks |
| Change impact | 3 team weeks per group and 2 comparison teams, else own history with 3 calendar weeks | verdict: the effect | keep |
| Change comparison table | 10 sessions, 5 deliveries and 5 pull requests per window | data: the whole table | show values and counts, gray change |
| Small-sample mark on person numbers | 10 deliveries, 10 human hours | label only | becomes the low confidence label |
| Cost and quality chart | 10 deliveries per dot | data: the dot | show hollow dot with label |
| Configurations | 5 sessions per configuration | data: the row | show with label |
| Spearman interval | 4 pairs | verdict | keep |
| Trim findings | 5 approvals, 20 calls at 10% failures, 5 long sessions, 40% idle spend | verdict: a finding | keep |

## Waves

### Wave 1: trust

- Plain bugs (in progress on `trust-bugs`): the PR tile, one pricing path, totals from one source, Leverage precision, `OTEL_LOG_TOOL_DETAILS=1` in setup, the session page with person and back link, finding links that keep filters, a scheduled GitHub sync.
- The metric registry, the change component and the low confidence label, on the overview, people, person page, usage tiles and digest.
- One count of approvals by hand, after the cause is found.
- The "data" minimums in the table above show their data with a low confidence label.
- A test that can fail: load the overview, `/attention`, `/permissions`, `/usage` and `/outcomes` on one seed and assert that the shared metrics agree. Each wave keeps this test green.
- By team: an "interactive deliveries" column next to Leverage.
- One default range of 30 days, with 90 days for `/drivers` and `/labels`.
- People: sort by name by default. The person page header says who can see the page ("You, the leads of platform and admins").

### Wave 2: drill, export, navigation

- The drill rule on every chart and table, with filter chips.
- A sessions list page with filters. Paging on `/outcomes`, `/waste`, `/people` and person sessions.
- CSV export and copy as text.
- A team filter with several teams on every page.
- Grouped navigation with a phone menu.
- Freshness lines on every card.

### Wave 3: new answers

- **People and adoption:** the stage per person with a sparkline of active days, Lapsed and Not started (count first, names to the person's own lead), practices against the team median (share of sessions with plan mode, subagents, skills, parallel sessions), an opt-in helper list, and an access log on each person page. The person page opens with a coaching summary: stage, practices against the team median, Trim. Cost on the person page is an estimate next to delivered work and the team median, never a ranked list.
- **Changes:** a change names what it rolls out (skill, model, rule, configuration), shows reach before and after next to the outcomes, and gives an effect and a verdict only after the reach and history gates. It adds total spend and spend per active person rows. One status line in severity order replaces the stack of warnings. Changes stay scoped to teams and repositories. Coaching for one person shows through the adoption stage and the practices on the person page, not through a change.
- **Health:** a page with one row per person: OpenTelemetry, hook, tool details, skill list, configuration, prompt features and client version, as present, missing or unknown. Missing is never zero. Each person sees their own row. Empty cards name the missing signal and link the fix.
- **Review and alerts:** a weekly review page per team with fixed sections (signals, focus, metrics), a month view with 3 months side by side, and copy as text. Alerts gate on event counts and windows, never on people, and send at most one message per period: a tool failure rate jumps, a source stops sending, a forecast passes the budget, a cost spike.
- **Cost:** the headline is "token cost per delivered change (API list price)". Allocation tables end with an Unassigned row and a coverage percent. The share of priced tokens shows next to each total, and an unpriced model is never $0. The forecast shows a band, refuses fewer than 2 weeks of history, and adds next month. It is a Monte Carlo simulation over the install's own history, a block bootstrap with no new dependency: the rest of the month is built from whole past weeks drawn from the last 4 to 8 weeks (and the matching weekdays of one more week for a partial week), 1,000 times. Whole weeks keep the weekly rhythm and keep busy runs of days together, so the band does not come out too narrow. A public holiday in the past or in the rest of the month swaps with a normal day of the same weekday. The median is the forecast and the 10th to 90th percentiles are the band, so a day with no spend is part of a draw and does not collapse the band. Next month and next quarter use a straight line through the last 8 to 12 weekly totals, with a band from the spread of the weeks around the line. The page explains the base in one sentence ("From the last 8 weeks: a typical week costs $1,900, from $1,400 to $2,600"). Public holidays come from `dayoff` (offline, no runtime dependencies), with one country and state setting for the install. Budgets show actual against budget by month. Waste names what it measures, and savings stay estimates that never add into realized numbers.
- **Tooling:** an MCP report like `/skills`, named configuration groups, tool failure drill-down by error kind, and drivers that compare sessions, so one team gets an answer.

## Open questions for a user test

These designs have no precedent in the research: gray "within noise" marks on plain changes, the practice comparison against the team median, named overlapping changes next to an effect, and the "who can see this" line with an access log. Test each one with real managers before it is final.
