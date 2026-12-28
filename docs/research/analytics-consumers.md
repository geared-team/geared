# Analytics consumers at 5718511

The page, chart and background callers sometimes use different clocks for the same work. A session can spend money, link a pull request and deliver it in three different periods.

Source references use file names and line numbers. Page files are in [live](https://github.com/geared-team/geared/tree/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared_web/live), chart files are in [components](https://github.com/geared-team/geared/tree/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared_web/components), and calculation files are in [analytics](https://github.com/geared-team/geared/tree/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared/analytics). Other paths start at `lib/`.

## Shared calculations and direct reads

A rollup stores a summary of raw records. `Rollups.all` applies access filters and combines complete days or hours with raw events for partial hours and invalidated sessions. It rebuilds missing turns and spans from raw records during backfill. See [rollups.ex](https://github.com/geared-team/geared/blob/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared/rollups.ex#L1098) at lines 1098 and 1155–1224.

| Measure | Calculation and source | Read path |
|---|---|---|
| Deliveries | `Overview.overview`, `delivery_rows` and `by_person` count linked pull requests by merge time. The first link determines the agent and session. Direct pushes do not count. | `overview.ex:60,164–256,310` reads pull requests, session facts and modes. The first session supplies the person and team. |
| Human hours | `Timing.human_seconds_windows` clips interactive spans to each window and counts overlaps once per person. Anonymous sessions count separately. A person can count in two teams but only once overall. | `geared/rollups.ex:509` builds `session_spans`. `timing.ex:84–110,142–205` caps presence at 5 minutes after the last action and excludes entire response waits over 5 minutes. |
| Agent hours | `Supervision.load` counts overlapping interactive turns once per named person per local day. It counts the full turn. It uses a 1-minute overlap threshold for peak concurrency only. | `supervision.ex:50,151–188` reads `session_turns`. It accepts human totals or reads spans separately. Keyboard time comes from `session_hours`. |
| Reported agent time | `Review.extras` calls `Analytics.headline`. The review uses the sum of reported agent seconds, with zero for missing data. Human hours still come from the overview. | `geared_web/review.ex:129–165` and `geared/analytics.ex:102,628` read raw delta metric points through `measures`. No turn overlap calculation applies. |
| Spend | `Overview.total_spend` and `spend_by_person` sum request costs in the window, including work without a merge. `Analytics.priced` separately reports estimates and missing prices. | `overview.ex:265–293` and `geared/analytics.ex:53` query `session_hours` independently. Missing prices can make the displayed spend a lower bound. |
| Ratios and quality | `Overview.numbers` divides interactive deliveries by human hours and all spend by all deliveries. Both inputs must be positive. It also calculates lines added plus deleted, median size, follow-up commits and rejection rates. | `overview.ex:126–160,220–234` uses merge time for size and resolution time for rejection. Totals use the underlying counts and hours. |
| Period comparison | `Analytics.period` shares one span query across current and prior windows and their UTC days. It compares merges with human work and resamples days 1,000 times for 95% intervals on both ratio changes. Incomplete history or stopped data suppresses comparison. | `geared/analytics.ex:222,322,364` calls `Overview` and `Outcomes.baseline`. The baseline compares merges in the same repositories. |
| Findings | `Trim.findings` accepts an overview and tool results or loads them. It adds savings, approvals, token use, long sessions, waste and unused tools. It alternates time and dollar rankings. `focus` selects up to three distinct kinds. | `trim.ex:63–163,367` requires 80% hook coverage for long sessions and waste unless no sessions qualify. For sessions over 4 hours, it compares their share of spend with their share of sessions that have a merge. Raw links supply merge status. |

## Pages

[The router](https://github.com/geared-team/geared/blob/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared_web/router.ex#L21) maps these paths to the callers below. `Leverage.area_findings` runs the full findings calculation before filtering by destination path (`geared_web/leverage.ex:17`).

| Page and caller | Calculations and reads |
|---|---|
| Home, `/` · `home_live.ex:76–118,145,183` | `Review.period` combines the shared period with session counts, linked pull requests, approvals, failure rates and reported agent time. Home reuses the overview and tool results for findings. It groups UTC days backwards into complete weeks and checks human time at 5, 15 and 30 minutes. |
| Delivery, `/delivery` · `delivery_live.ex:75–96,155–208` | The answer uses the home period. `Delivery.delivery` follows sessions with events through commits, links and merges. `SlipFlow` groups follow-up work and final states. `Trim.delivery_findings` runs only coverage and long-session rules. |
| Delivery table and merged changes · `outcomes.ex:27,61–110,258` | The default table selects any raw link in the window. The delivered filter supplies merge URLs instead. `Outcomes.merged` splits each linked session’s full cost equally across all its pull requests, including those outside the window. |
| Spend, `/spend` · `dashboard_live.ex:210–261,392–435,463` | `priced` supplies current spend. `Overview.total_spend` supplies prior spend. `series` groups by time and agent. Breakdowns use person, team, plan and model. `Delivery.cost_split` allocates window costs by repository, agent or issue. `CostLines.by_month`, forecasts, spikes and area findings load separately. |
| Waste, `/waste` · `waste_live.ex:44,64` | `CostFlow.sessions` and the shared waste summary split window spend across linked pull requests. Waste includes closed requests and coding sessions without a commit. Other work without a commit stays separate (`cost_flow.ex:20–52`). |
| Adoption, `/adoption` · `people_live.ex:194–205,259–283` | `People.numbers` shares spans across periods and calls `Overview.by_person` (`people.ex:295–348`). Prompt and approval days drive stages and active hours. Other reads supply practices, team timelines, merged costs and usage series. |
| Person, `/people/:person` · `person_live.ex:166–197,599` | The person’s period and review supply totals and changes. Findings reuse the overview. Separate reads supply team medians, practice comparisons, stages, skills, friction, recent sessions and repository timelines. |
| Attention, `/attention` · `attention_live.ex:53–74,275` | `AttentionReport` shares human seconds with supervision and adds autonomous deliveries, prompts, approvals and waits. `AttentionFlow` reads turns and raw links, prioritizes simultaneous activities and splits ties across sessions (`attention_flow.ex:117,200`). |
| Sessions, `/sessions` and `/sessions/:id` · `sessions_live.ex:118–131,191`, `session_live.ex:46–67` | `SessionList.list` groups window cost and spans by main session, with links from any time and optional cost shares. Concurrent sessions can each count human time. `Sessions.session` reads full raw history and measures. `SessionAnatomy` combines turns and events. |
| Changes, `/changes` · `changes_live.ex:113–150` | `Annotations.Comparison` uses the shared period plus activity, approvals, tools, skills and model costs. Reach controls whether `Impact.estimate` compares team weeks with comparison teams or their own history. |
| Practices, `/practices` · `practices_live.ex:47,136` | `SessionDrivers.sessions` joins interactive session costs, `Practices.signals` spans and `Skills.deliveries` first-session merges. It adjusts delivery rates, spend per delivery and human hours per delivery for work type. Findings require 30 sessions and 10 deliveries per side and a 95% interval that excludes zero (`session_drivers.ex:155–203`). |
| Context, `/context` · `context_live.ex:52–70` | `Context` groups token costs and tool sizes. `Savings.estimates` estimates savings from model changes, shorter context, skills and large outputs. Area findings run separately. |
| Toolset, `/toolset` · `toolset_live.ex:188,399–434` | Tool results compare calls and failures across windows. Server, skill, plugin and subagent queries add use and costs. The page calls `Trim.tool_failures` and `unused_toolset` directly. |
| Permissions and failures · `permissions_live.ex:53–95`, `tool_failures_live.ex:44` | `Permissions` calculates manual approvals, decision waits and suggested rules. Permissions uses area findings. `ToolFailures.kinds` combines raw error details with summary counts when details expire. |
| Data health and labels · `health_live.ex:38–62`, `labels_live.ex:27–28` | `Health`, `Readiness.pricing` and `Delivery.hook_coverage` report signal and price coverage. `TurnLabels` compares personal labels with turn classifications. |
| Settings · `settings_live.ex:111,147` | `Notify.month_spend` supplies budget use. The test digest follows the same path as the weekly notification. |

## Chart families

[ChartLinks](https://github.com/geared-team/geared/blob/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared_web/components/chart_links.ex#L17) names the views. [ChartLive](https://github.com/geared-team/geared/blob/5718511e7c52ed58b00dcd1d5d40a4e5514c2012/lib/geared_web/live/chart_live.ex#L70) calls each component’s loader with the page filters. `ChartPeople.rows` shares one human time result between `Supervision.load` and `Overview.by_person`, then joins named people from both results (`geared_web/chart_people.ex:5`).

| Family and views | Calculation and read path |
|---|---|
| Weekly · P1, P2, C1, C10 | `weekly_charts.ex:15–54,178` builds up to eight local Monday weeks, including partial weeks. P1 queries overview ratios. P2 uses chart people for weekly totals and ratios. C1 and C10 group leverage by week or person. The full range gets a separate query. |
| Comparison · N1, N9, P8, 9, 1b, 8, 6, 7, 3 | `comparison_charts.ex:8–18,81–94` uses chart people for cost, output, time shares, profiles and agent hours per human hour. Local division allows zero numerators. N1 can load a prior position. |
| Delivery · C4, C7, P4 | `delivery_charts.ex:8–51,156–175` uses `Outcomes.merged` for C4 cost distributions. C7 and P4 join local daily merge counts from `Overview.delivery_rows` with a direct hourly spend query. P4 separates the mean daily rate from the period ratio. |
| Spend · N5, P3, P10 | `spend_charts.ex:11–55,107` uses `Allocation.split` for spend shares and concentration. N5 adds merge costs for people and teams. P10 calls `Burn.burn` for the current month across agents and checks source freshness. |
| Flow · C6, C6b, C6c, A2 | `flow_charts.ex:9–61` calls `CostFlow.paths` by team, person or session. A2 uses `SessionTimeFlow.rows` to assign elapsed session time to events and outcomes. It reads turns and raw events (`session_time_flow.ex:7–45`). |
| Tools · T1, T2, T2tree, T4, T3, T7 | `tool_charts.ex:10,44,72,122,189` uses skill lists, coverage, estimated skill costs and tool failure rates. T3 and T7 query tool rollups directly for call counts and result sizes. T7 adds skill text to estimated token shares. |

## Consumers outside page rendering

| Consumer | Calculation and source |
|---|---|
| Weekly Slack digest and command line | `geared/notify.ex:143,241` and `mix/tasks/geared.digest.ex:15` call `Digest.build` through `Notify.digest`. The digest reuses the 7-day period, review and focused findings for a team or organization. It selects deliveries, spend, human hours, lines and ratios (`geared/notify/digest.ex:25–88`). |
| Scheduled alerts | `geared/notify/scheduler.ex:30` calls `Notify.run`. Budget checks use `Analytics.total_spend`. Forecast and spike checks read daily costs independently through `Burn`. Tool and silence alerts use `Alerts` separately from findings (`geared/notify.ex:166,250–297`, `burn.ex:66–105`). |
| Attention report cache | `geared_web/attention_report.ex:31–80,98–123` prepares organization reports for 7 and 30 days every 5 minutes. Matching requests can reuse human hours, agent hours, flows and autonomous counts for up to 15 minutes. Other requests calculate them live. |
| Change analysis | `geared/annotations/comparison.ex:157,214` reuses the period. `geared/annotations/impact.ex:136` calls `TeamWeeks.rows` instead. It independently groups spend, spans and first-link merges into 7-day weeks from the change hour across agents (`team_weeks.ex:60,106–184`). |
| CSV exports and copied review | `geared_web/controllers/export_controller.ex:20–55` calls each page’s export function. Supervision uses cached or live rows. Cost lines split model rollups by token type and repository (`cost_lines.ex:152–176`). `home_live.ex:183–187` passes review cells and focused findings to `Review.markdown`. |
