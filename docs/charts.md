# Charts and comparisons

## Explore charts

Select a chart under Explore on Home, Delivery, Attention, Token cost, Context, Toolset or a person page. Select a tab to change the view. The X label identifies the horizontal axis. The Y label identifies the vertical axis.

Move the pointer over a mark or use the keyboard to read its values. On a touch screen, tap a linked mark once to see the values. Tap it again to open the link. Press Escape to close the tooltip. With no tooltip open, press Escape to return to the section with the date and team filters.

On Adoption, select **Show outcomes and comparison charts**. Only leads and admins can compare people. The weekly charts show up to eight weeks. An asterisk marks a partial week. The totals use the full selected period.

Geared divides the estimated token cost by the number of merged agent pull requests to calculate cost per merge. Merges per human hour uses only interactive merges. The session time chart counts overlapping sessions separately. It estimates time from the intervals between events.

## Flow charts

Geared follows the token cost, the agent pull requests and the human hours of a period from start to end. The attention flow is a Sankey chart (`GearedWeb.Viz.sankey/1`). Every flow goes through every column, so each column adds up to the total. A flow that ends early goes on through a light "carry" node, for example "Not merged". The chart has a table view with the values.

### Where the token cost goes

Geared splits the token cost for the period in USD (`Geared.Analytics.CostFlow`) by:

1. The work type (code, research, operations, reading or chat), the team and the agent. A split by thread is not there, because it made the query about twice as slow (see `docs/research/rollups.md`).
2. The outcome of the main session: merged, pull request open or not synced, pull request closed, a commit without a pull request, code with no commit, or other work with no commit. The cost of a session is split evenly across its pull requests.

"Token cost that never reached main" is the waste. Waste needs the intent to write code:

- A code session with no commit. A session is code when it committed or edited files.
- A pull request closed without a merge.

A merged pull request is not waste. A research, operations, reading or chat session without a commit is not waste. Each waste step links to the page `/waste`, which lists the sessions of that step for the same period and filters, the largest first.

### Path of the agent pull requests

The delivery page follows the agent pull requests of the period (`Geared.Analytics.SlipFlow`). A pull request counts when one of its links is in the period.

1. Agent pull requests.
2. First pass (no commit after the pull request opened), follow-up commits, or not known.
3. Merged, closed, or open (also not synced).

Each step opens its pull requests in the pull request table.

### Attention flow

The attention page (`/attention`) follows the human hours of the period (`Geared.Analytics.AttentionFlow`). The unit is the human hour of the overview at every column, so the first column is the same number as the human hours of the Leverage answer.

1. Human hours: for each person, the time with at least one human segment, added over the people (see "Human hours"). The flow and the overview read the same segments, so the first column is always the human hours of the overview.
2. Activity:
   - Agent running: the time inside a turn, until 5 minutes after the last human action in the turn. A person can leave the desk during a turn, so this value can still be too high. The page also shows the in-turn time without the limit, as an upper bound.
   - Steering, Relaying or Other: the wait after a turn, up to 5 minutes, goes to the human action that ends it, by the group of the class of the next prompt (see "Turn classes"). Other is a neutral class, or a wait that the end of the session closes. A wait whose prompt is after the end of the period gets the class of that prompt. The wait includes the time that the person reads and checks the agent output, because no hook shows when the review stops. Relaying comes from the shape of the prompt, so it is a heuristic.
   - Approving: the wait for a permission decision is inside a turn. So this time stays in Agent running, and the page shows the count of approvals by hand and the measured wait (`Geared.Analytics.Permissions.waits/1`). Every page reads this count from the permission decisions, the same source as `/permissions`.
3. Session: delivered (a merged agent pull request of the session or its Codex threads, at any time), committed only, or no commit.

The priority rule for parallel sessions: at each instant of the human time of a person, the activity is the highest of Steering, Relaying, Other and Agent running, in this order. The instant goes to the sessions with that activity, split evenly. So no hour counts twice. The even split of a tie is a guess.

Above the chart, the page shows the human hours with limits of 15 and 30 minutes, Agent running without the limit, and the share of the counted Claude Code waits with an `idle_prompt` notification.

Autonomous sessions use no human hours, so they are not in the flow. A line above the chart gives their agent hours and their deliveries.

Minimums: the flow shows its values for any count of turns. Below 50 human turns, as for the turn classes, the flow has a low confidence label with the count. The page is for teams only. It has no view for one person.

### Session anatomy

The session page shows the whole session on one time axis (`Geared.Analytics.SessionAnatomy`). Each lane is one kind of activity:

- **Steering, Relaying and Other:** the waits before the next human action, by the class of the next prompt. A wait that the end of the session closes is Other.
- **Agent running:** the time inside a turn until 5 minutes after the last human action. The rest of the turn shows as a faint bar: the upper bound, which is not counted.
- **Approvals:** the decisions by hand, as markers at the decision. The tooltip has the wait from the `PermissionRequest` hook, when the prompt has one.
- **Subagents:** each subagent from its start to its stop, and each Codex thread of the session.
- **Tool calls:** one lane for each of the 6 most used tools and one for the others. A call runs from its end minus its duration to its end.
- **Commits and pull requests:** each commit with its short SHA, and the link, the merge and the close of each pull request. A fact after the end of the session shows below the chart with its date.

The human lanes come from the same human segments as the human hours, so their sum is the human time of the session. The axis fits the whole session, and a bar is at least 2 px wide. Marks of one lane that would touch on the screen merge into one mark, and its tooltip gives the count. Every mark has a tooltip, and the table view lists every mark with its start and duration. The page follows the access rules of the session page: a member sees only their own sessions.

## Cost charts

Three charts answer where the money goes, what it buys and when the agents run. Each chart has hover tooltips or a table view.

### Token cost that never reached main

The delivery page shows the waste in one line (`GearedWeb.CostViz.waste/1`): the token cost of code sessions with no commit and of closed pull requests, with its share of total token cost (see "Where the token cost goes"). The line links to the `/waste` list of its sessions.

### Budget burn-up

The Token cost page compares the estimated cost for the current calendar month with the budget (`Geared.Analytics.Burn`). The month and its days are in the dashboard time zone, as for the budget alerts.

- The budget is the setting of the one team of the view, or the setting for all teams. A view of some teams, but not all, has no budget. The budget covers all agents, so this chart ignores the agent filter.
- A week is 7 full days that end before today. The history starts on the first day with token cost. With fewer than 2 full weeks of history, the card shows no forecast and the number of days it has.
- Forecast for the month end: Geared builds the rest of the month 1,000 times from whole weeks, drawn at random from the last 8 full weeks. A part of a week at the end takes the matching days of one more drawn week. The median is the forecast, and the 10th to 90th percentiles are the band. A fixed seed gives the same forecast for the same data.
- Public holidays: the settings page has one holiday region for the install, a country and an optional state from `dayoff`. A drawn holiday on a normal day takes the median of the normal days of its weekday. A drawn normal day on a holiday takes the median of the past holidays. Without a region, all days are normal.
- The card says what a typical week costs: the median of the drawn weeks, from the 10th to the 90th percentile.
- Next month and next quarter: a least squares line through the last 8 to 12 weekly totals. The band adds the 10th and the 90th percentile of the distances of the weeks from the line, once for each week of the period. The next quarter is the calendar quarter after the current one. With fewer than 8 full weeks, the card says how many more weeks it needs.
- A day is far above normal when its token cost is more than twice the median of the 14 days before it, and more than that median plus 3 times the median absolute deviation of those days. A day after 14 days with a median of zero is not marked. An orange dot marks such a day.

## Practices

The practices page (`/practices`) shows which ways of working go with more delivered changes or a lower cost. Only admins and leads can open it. The unit is a session, not a team week, so one team or a new install gets an answer (`Geared.Analytics.SessionDrivers`).

- **Comparisons:** each practice, each skill that a session ran and each MCP server that a session used. A comparison puts the sessions with it against the sessions without it.
- **Practices:** plan mode, subagents, a skill, an MCP server, parallel sessions, and three bands of the median prompt length of the session: short (under 100 characters), medium (100 to 499) and long (500 or more). A band compares its sessions with the sessions of the other two bands.
- **Parallel sessions:** an engaged span of the session overlaps an engaged span of another main session of the same person (`Geared.Analytics.Practices`).
- **Missing signal:** a session without the signal of a practice is on neither side, so a missing signal is not "without". For an MCP server, the sessions without it are the sessions that have the server in a list and did not use it.
- **Work type:** the sessions without the practice count with the work type mix of the sessions with it, because some practices go with some tasks, for example plan mode with code.
- **Metrics:** the delivery rate, the cost per delivered change and the human time per delivery.
- **Gate and interval:** values and counts always show. An effect needs 30 sessions and 10 delivered changes on each side. The interval is 95%.

People choose a practice for some tasks and not for others, and the work type catches only part of that. So a difference is a correlation, not a cause.

## Changes: before and after

The changes page answers the question "did the change help?". Examples: "we switched the default model to Opus 5.5 on the 3rd", "we rolled out CLAUDE.md v2", "team Platform started using the review skill".

A change has a date and time, a title, an optional note and a scope. The scope is all teams or one team. A change can also name one repository, but the repository is only a label: the numbers cover the whole team. Enter the time in the dashboard time zone (`GEARED_TIMEZONE`).

Who can do what:

- **admin and lead:** add, edit and remove changes, for all teams or for any team.
- **member:** reads the changes.

Everybody sees the changes for all teams and the changes of their own teams. The comparison of a change for all teams covers only the teams of the person.

### The comparison

Geared compares two windows of the same length: the days before the change and the days after it. Choose 7, 14 or 28 days. The default is 14 days. The numbers come from the same functions as the other pages:

- Leverage and Cost, from the overview totals.
- Cost per session and active people.
- Time to merge and commits after open, for agent and for human pull requests.

Each row shows the value before, the value after, the change and the sample size of each window. A share changes in percentage points. The other numbers change in percent.

Rules:

- **Cut at now:** the after window never goes past now. When the after window is not complete, the before window gets the same length, and the page says how many days the windows cover.
- **Full data:** when the data does not cover the whole before window, the page shows no comparison. The home page uses the same rule.
- **One verdict for each metric:** the values, the samples and the change always show, in gray. The rows of Leverage and Cost also show the effect by week (see "Change impact by week"), with its 95% band and the same verdict as the status line. When the band includes 0, the verdict is "within noise". The other rows have no band, so they have no verdict.
- **Teams off:** when the org has no teams, every change is for the whole org. The numbers and the labels do not use the team of the change, and the page says that teams are off.
- **Overlap:** when another change falls inside the windows, the page shows a warning. Two changes overlap when one of them is for all teams, or when both are for the same team.

The comparison shows what changed in the same period. It does not show that the change caused it.

### Change impact by week

Below the comparison, the page shows the weekly Leverage and Cost of the team of the change against a comparison group: a difference in differences. Without enough comparison teams, the page compares the team with its own weeks before the change. Each metric has its own chart, and the card says which method each metric uses.

- **Weeks:** 7-day weeks from the time of the change, at most 6 before and 6 after it. Only complete weeks count. A week after the change must end before now, and a week before it must start after the first data.
- **Teams with the change:** the team of the change. For a change for all teams, all the team weeks that you may see.
- **Comparison teams:** the other teams that you may see, without the teams that have their own change in these weeks. A lead gets no numbers of a team outside their teams. A change for all teams has no comparison teams.
- **Team weeks:** the numbers of each team in each week come from the same rules as the overview (`Geared.Analytics.TeamWeeks`).
- **Comparison:** each of the four groups (with and without the change, before and after) needs 3 team weeks with a value, and the comparison group needs 2 teams. The effect is the change of the mean of the team with the change from before to after, minus the same change of the comparison teams. The chart shows the comparison teams moved to the same level before the change.
- **Own history:** when the comparison does not have enough data, the teams with the change need values in 3 calendar weeks before and 3 after. For each team, the page takes its mean after minus its mean before. The effect is the average over the teams, weighted by their team weeks with a value. So the mix of teams in each week cannot move the effect. The bootstrap draws the weeks again within each team. The chart shows the mean before and the mean after as two dashed lines.
- **Band:** the 2.5% and 97.5% quantiles of the effect over 2,000 bootstrap samples. Each sample draws the team weeks of each group again, with replacement. The seed is fixed, so the band is the same at each load.
- **Not enough data:** below these sizes, one team week can move the effect by its whole value.

Limits: the comparison assumes that both groups would move in parallel without the change. The own history also includes everything else that changed in the same weeks, such as the season, team changes or other changes. So it is weaker evidence than a comparison. The weeks of one team are not independent, so the band is too narrow when a team has a trend of its own. Another change in the same weeks shows a warning.

## Savings estimates

The context page estimates in dollars what four changes would have saved in the period. Each estimate shows its rule, its assumptions and the sessions behind it. A trim finding shows "about $X in this period" when an estimate applies, with a link to the rule on the context page.

Geared prices tokens at the list prices in `config :geared, :model_prices`, scaled by the cost that the agent reported for each request. A request on a model without a list price gets no estimate.

- **Small work on expensive models:** a session is small when it has at most 20,000 output tokens and 15 tool calls, and lasts at most 20 minutes. Geared prices the same tokens on the cheaper model in `config :geared, :cheaper_models`, for example `claude-opus-5-5` to `claude-sonnet-5-5`. A model without an entry has no cheaper alternative. The cheaper model can need more turns, so the estimate is an upper bound.
- **A new session after a long context:** when the context of a request passes 200,000 tokens, Geared assumes that the person starts a new session after that request. The new session has 50,000 tokens: 45,000 for the system prompt, tools and project files, and a 5,000-token summary. Each later request reads less context again, at the cache read price. The cost to write the new context and the summary comes off. Geared counts one new session only, so the estimate is low for very long sessions. The limit of 200,000 tokens is 4 times the context of a new session. In the cost by age table of the demo data, the context per request passes 200,000 tokens after 1 to 2 hours, and the cost per request grows with it. Models with a context window of 1,000,000 tokens often pass the limit early: in local Claude Code transcripts, the median request reads 327,000 tokens. On those models, the estimate is large.
- **Skills that stay in the context:** Geared cannot tell if a session used a skill. So this estimate is the cost to carry each loaded skill through the later requests of its session. The size of a skill is the length of its skill text (`body_bytes`) in the skill list of the session, from the Geared client. Claude Code reports only the size of the Skill tool result, which is a short line: in local transcripts, the median Skill tool result has 118 characters and the median skill text has 5,030 characters. Without a skill list, the result size counts only when it is larger than 1,000 bytes, because some agents put the skill text in the result. Else the load has no estimate.
- **Large tool outputs:** an output of 40 KB (10,000 tokens) or more is large. Geared assumes that a subagent reads the output and returns a 2,000-token answer. The estimate is the cost to carry the rest through the later requests of the session.

A skill or a tool output stays in the context for each later request that has at least the context of the first request after it. A request with a smaller context is a subagent or a session after compaction. No request carries more tokens than its cache reads. Claude Code sends the requests of a subagent with the session ID of the parent. When a subagent reads a large output, the main requests after it also count as carrying it, so the estimate can be high.

The rules overlap: a request in a long session can also carry a skill. Do not add the estimates of the rules. The total on the context page counts each request once, at its largest estimate.

The thresholds come from local Claude Code transcripts: the median session has 2,500 output tokens and 7 tool calls, and the median first request has 48,000 tokens of context.
