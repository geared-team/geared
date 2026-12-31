# People and attention

## Per-person numbers

Admins and leads see the numbers of every person. A member sees only their own person numbers, and the org totals. Without teams, the person page compares a person with the median of everyone. With teams, it compares them with the median of their team.

### Definitions

The numbers of a person have the same definitions as the numbers of a team (see "Deliveries"). One function, `Geared.Analytics.Overview.by_person/1`, computes them with the same queries as the team numbers. The person page reads the same rows, so the people table and the person page never disagree.

- **Leverage:** the deliveries of the interactive sessions of the person, divided by their human hours.
- **Cost:** the token cost of the person, divided by their deliveries.
- The person of a delivery is the person of its session: the `user.email` of OpenTelemetry, else the account ID, else the email of the hook rows (Cursor).
- The human hours of a person are the union of the human intervals of all their sessions, as for a team (see "Supervision load").

The people of a team add up to the team for deliveries, human hours and token cost. A person who works for two teams counts in each team, and once in the total. A ratio does not add up: the Leverage of a team is not the mean of the Leverage of its people. For example, 2 changes in 2 h and 1 change in 30 min give a mean of 1.5 per hour, but the team has 3 changes in 2.5 h, 1.2 per hour.

### Small samples and changes

A count of n deliveries has a relative error of about 1/√n: about 70% for 2 deliveries, 32% for 10 deliveries and 16% for 40 deliveries. So a ratio from a small base gets a "low confidence" label with its count: in the answers, in the people table, as a ring on the map and as a hollow point on the weekly charts. The threshold is in `config :geared, :low_confidence`, with a version:

- **Leverage:** fewer than 10 deliveries of interactive sessions, or fewer than 10 human hours.
- **Cost per change:** fewer than 10 deliveries.

The change from the previous period shows only when the data covers the whole previous period. A rate, such as the tool failure rate, changes in percentage points. Other values change in percent. The color says better (green) or worse (red), from the direction of the metric, and the text says the same word. A neutral metric, such as token cost, has no color. A change is gray and says "within noise" when either period is low confidence. On the overview, the person page and the digest, a change is also within noise when its 95% interval includes 0. The interval comes from 1,000 bootstrap samples of the days of both periods, and each day keeps its deliveries, human hours and token cost together. The people table uses only the count rule.

`GearedWeb.Metrics` defines each shared metric once: its name, its base, its formatter, its direction and whether it is a rate. A ratio with a base of 0 shows "–".

### The adoption page

- **Table:** one row for each person, with the adoption stage and small bars for the human time and the delivered changes. Each column sorts, and the table opens in name order, so the page does not open on a rank. A row "No person in the data" has the sessions without a person, so the rows add up to the org.
- **Charts:** the active people per week and the adoption stages, and the numbers by team when teams exist.

### The person page

- **Weekly line:** changes per human hour for each of the last 8 weeks of 7 days, as one line.
- **Agent profile:** the agents and models, with their share of the sessions and of the token cost. The MCP servers, the slash commands and the subagent types. The permission mode of the human turns, and the share of approvals that a rule gave.

Limits:

- A session that uses two models counts for each model, so the shares of sessions can add up to more than 100%.
- An MCP server comes from the tool name `mcp__<server>__<tool>` that Claude Code sends. A tool of another agent without this name is not an MCP tool.
- Claude Code sends the name of a built-in slash command. It sends `custom` or `mcp` for the commands of a project or an MCP server, so all of these count as one command each.
- The permission mode comes from the hook prompt. A session without the hook has no mode.

## Habit and supervision load

### Active days and habit

An active day is a local date with at least one human prompt in an interactive session or one permission prompt that the person answered by hand. A human prompt follows the rules of human time: a hook prompt with the origin `human`, or the OpenTelemetry prompts of a session without hook prompt IDs. Agent work alone does not count, for example a model request, a Stop while a background task runs, a task notification or an autonomous session. The "Active days" column of the adoption page uses this rule.

The adoption page shows the habit of each team in the 28 local days that end today. 28 days have 20 weekdays. Each person gets a band from their active days in these 28 days:

- Tried: 1 day.
- Occasional: 2 to 7 days.
- Regular: 8 to 15 days.
- Daily: 16 days or more, 80% of the weekdays.

For each team, the page shows how many people are in each band, and the coverage: the people on the team roster in the regular or daily band, divided by the people on the roster. The roster is the members of the team on the admin page. A team without members shows "No roster". The band of a person counts all their active days that the page shows: with a team filter, or for a lead, only the days in those teams. A person counts for each team that they worked for.

The bands count the people with an active day for the team. The coverage counts the roster. A cell shows its numbers for any number of people.

### Supervision load

The supervision load shows how much agent work each person watches over. These are signals to talk about with the person. Only interactive sessions count, so a nightly CI run does not flag a person. Days and hours are in the dashboard time zone.

- **Parallel sessions:** for each day, the highest number of sessions in a turn at the same time for at least one minute. Geared shows the median and the highest of these daily peaks. The minute keeps out short internal threads, such as the one that the Codex terminal UI starts next to each session.
- **Agent hours:** the time that at least one session of the person was in a turn. A turn starts at a human prompt and ends at the Stop hook, or at the last event before the next human prompt. Geared cuts a turn at midnight.
- **Human hours:** the human segments of the turns, merged over the parallel sessions of the person (see "Human hours"). The keyboard time that Claude Code measures is a detail next to it.
- **Agents waiting:** the time from the end of a turn to the human action that answers it, for waits of 5 minutes or less (see "Human hours").
- **Short prompts and approvals by hand:** for each agent hour.
- **After hours:** sessions that started before 8:00 or from 19:00, or on a Saturday or Sunday.
- **Long days:** days with more than 10 agent hours.

The adoption page has one row for each person, under a total row for each team. The person page shows the period and each of the last 8 weeks. A week ends at local midnight.

The Codex terminal UI starts an internal thread with its own conversation ID and no marker. That thread counts as one more interactive session in the session and after-hours counts.

### Human hours

A human hour is time when an agent needed a person, plus a short time of attention after each human action. `Geared.Analytics.Timing` has the rules, and every page reads the same rules:

- **Human actions:** the prompt of a turn when a person started it, the decisions by hand and the interrupts inside the turn. A prompt that an agent started is not a human action: a subagent hand-back, a message from another session, a task notification, or a prompt after a turn that ended with a session cron.
- **Agent running:** from the first human action of a turn to the end of the turn, but only until 5 minutes after the last human action in the turn. A turn of 45 minutes without input after its prompt gives 5 minutes.
- **Wait:** from the end of a turn to the human action that answers it: the next prompt when a person started it, or the end of the session, whichever comes first. A wait of 5 minutes or less counts in full. A longer wait is time away and adds nothing. A wait before a prompt that an agent started has no answer, so it adds nothing.
- **Union:** the human time of a person is the union of these segments over all their sessions, so it can never be more than the wall-clock time. The human time of a team is the sum over its people.

Both rules use a limit of 5 minutes. Home and Attention also show human hours with limits of 15 and 30 minutes. Home shows changes per human hour for each limit. The band loads after the page. Claude Code sends an `idle_prompt` notification after about 60 seconds without typing. The attention page shows the share of the counted waits of Claude Code sessions with hooks that had this notification.

The session end closes the last wait for Claude Code, Codex, Cursor and Gemini CLI, when it comes within 5 minutes. Codex also ends a session after 30 minutes idle, so that end adds nothing. The wait includes the review of the agent output, because no hook shows when the review stops.

The session timeline shows a Human time lane: the union of Agent running and the counted waits. Its bars add up to the human time of the session.

Limits:

- A prompt after a turn that ended with a session cron counts as started by the agent, because the cron can have started it. With a cron that stays scheduled, every later prompt of the session is agent-started, so the session loses its waits and the in-turn time of those prompts. The turn classes use the same rule.
- An interrupt or a decision by hand is the only evidence that a person is present inside a turn. A person who watches a long turn without acting counts for 5 minutes after the last action.
- The even split of an instant across parallel sessions is a guess.

Planned work, not built yet:

- **Approving:** a node of its own above Agent running. Geared already measures the wait of each permission prompt: from the `PermissionRequest` hook to the decision by hand of the same session and tool (`Geared.Analytics.Permissions.waits/1`). The flow does not use it yet. A real capture of a Claude Code session with `PermissionRequest` and a hand `tool_decision` must first confirm the order and the gap. Until then, approval time stays in Agent running, and the page shows the count of approvals by hand and the measured wait.
- **Traces:** the Claude Code span `claude_code.tool.blocked_on_user` gives the approval wait directly. Geared does not accept `/v1/traces` yet, and the span needs the same capture first.

## Turn classes

The turn classes split the waits in the flow of the human hours on the attention page into Steering, Relaying and Other. They also give the relay share on the practices page. This is a description, not a score. No study validates these rules yet.

The client computes fixed features of each prompt on the machine and sends no text (see "The Geared client"). Geared adds what it knows about the turn:

- The end of the turn before.
- Decisions by hand, also plan decisions.
- Interrupts, the permission mode and permission waits.

Then one rule table, `Geared.Analytics.TurnClasses`, gives each human turn one class. Geared classifies when a page reads the turns, so a change of the rules applies to all history at once. The labels page shows the version of the rules. This is version 2. Version 2 has the same rules as version 1 and adds the labels (see "Labels"). `TurnClasses.classify/2` keeps the rules of each version, so version 1 gives the same classes when a later version changes a rule. The first rule that matches gives the class:

1. **Agent-started** (excluded): an agent started the prompt (origin `agent`, `cross_session` or `task`), or the turn before ended with a session cron.
2. **Housekeeping** (neutral): a built-in slash command such as `compact`, `clear`, `context`, `model` or `exit`.
3. **Plan** (steering): the prompt is in plan mode, or the turn before left plan mode through `exit_plan_mode` or a plan approval by hand.
4. **Correction** (steering): the turn before was interrupted or had a rejection by hand. The prompt has own text that is not an acknowledgement and not mostly a paste.
5. **Answer** (steering): the turn before ended with a question. The prompt has 1 to 99 characters of own text and is not mostly a paste.
6. **Error paste** (relay, id `failure_report`): a stack trace in a marked paste that is most of the prompt, with less than 100 characters of own text.
7. **Continue** (relay): an acknowledgement such as "continue" or "yes" with no paste, after a completed turn that did not end with a question. The permission mode must be known, because a short "yes" in plan mode is plan review.
8. **Retry** (relay): an acknowledgement such as "try again" with no paste.
9. **Instruct** (steering): 20 or more characters of own text.
10. **Unclassified** (neutral): no rule matched.

The rules of a turn end:

- Claude Code reports a failed turn with `StopFailure`. Only OpenTelemetry events count toward API error totals.
- Claude Code reports an interruption with `Interrupt`. A system or session stop does not count as human activity. An explicit interruption takes precedence over tool cancellations.
- A turn is interrupted after a Codex `Interrupt`, a Cursor `stop` with the status `aborted`, or a tool failure by interrupt.
- Claude Code runs no Stop hook after an interrupt. So a Claude Code turn with no turn end, no API error and a next prompt is interrupted. This rule applies only in a session with at least one turn end, because then the Stop hook runs.
- A turn is completed after a turn end with no running task.
- Else Geared does not know the end.

Limits:

- A turn without a feature that a rule needs is unclassified, never a wrong class. Turns from older clients and from OpenTelemetry alone are unclassified.
- A prompt of 10 lines or more without paste markers has an estimated paste. Its own length is then the whole prompt, and its paste ratio is a guess. So it is never an Error paste or an Instruct, and it is often unclassified. This applies to all agents, also to a long typed prompt in Claude Code.
- Codex sends no last message on `Stop`, so a Codex "yes" is never a Continue.
- Cursor and Gemini CLI send no permission mode. Their acknowledgements are never a Continue, and their plan turns count as Instruct.
- Echo (a paste of the agent output) needs a similarity to the agent output, which the client does not compute yet. The report planned Echo for version 2, but versions 1 and 2 have no Echo class, so a paste of a stack trace that the agent showed counts as an error paste.
- Geared has no capture of a plan approval decision (`ExitPlanMode`), of a cron that starts a prompt, or of `permission_mode_changed`. These rules follow the agent documentation.
- A hand-back of a subagent or a task notification is not a turn. The page counts these prompts apart, as agent-started prompts inside turns.

Rules for the shares:

- A team cell shows its shares for any count of turns. Below 50 human turns (`config :geared, :min_turns`), the cell has a low confidence label with the count. A share from fewer turns changes too much from week to week. The number of people does not matter.
- The page shows no class mix of a person and no order by a class.

### Labels

No study validates the rules, so a person can label some of their own turns on the page `/labels`. This is optional.

- The page lists the last 40 turns of the person in the last 14 days, with what Geared knows of each turn: the own text length, the paste ratio, the short reply, the structure flags, the command, the plan mode and the turn before. Geared has no text of a prompt.
- The person selects the class that they meant and saves it. Only then does the page show the class of the rules, so the rules do not steer the label.
- A person can label only their own turns. Geared finds them in `session_turns` by the email of the login, also when the person sends a forged session or time. A session whose person is an account ID and not an email cannot get labels.
- `turn_labels` stores the session, the start of the turn, the person, the label, the class of the rules and the version of the rules. A second label of a turn replaces the first. "Delete my labels" deletes all labels of the person.
- The page compares the labels of version 2 with the rules for the teams of the viewer, for the turns of the last 90 days. It shows each class of the rules with the number of labels and the share with the same class. A class needs 50 labels, else it shows "Fewer than 50 labels". The page shows no total and no person.
