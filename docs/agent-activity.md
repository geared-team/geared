# Agent activity

## Skills

The toolset page (`/toolset?kind=skill`) shows which Claude Code skills people have installed, which skills they run, and how sessions with a skill compare with other sessions.

### Installed skills

At each `SessionStart`, the Geared client sends the names of the installed skills to your Geared server. It reads three places, as Claude Code does:

- **project:** each folder with a `SKILL.md` in `.claude/skills` of the session folder and of each parent folder up to the root of the git repository.
- **personal:** each folder with a `SKILL.md` in `~/.claude/skills`.
- **plugin:** the skills in the `skills` folder of each enabled Claude Code plugin, from the install folder in `~/.claude/plugins/installed_plugins.json`. Their name is `plugin:skill`, the name that Claude Code reports when the skill runs. A plugin skill has no folder name.

The name of a skill is the `name` in the front matter of its `SKILL.md`, else the folder name. This is the rule of the Claude Code skills documentation. Claude Code reports a slash command with the folder name and a Skill tool call with the front matter name. So the client also sends the folder name when it is different, and Geared counts both names as one skill. The same rule maps a skill name in the context sizes (`geared_context`) to the skill, so its context cost belongs to the skill also when the agent lists the skill under its folder name.

The rules:

- The client sends the name, the scope and the folder name. It never sends the content of a skill or the path of its folder.
- The client also sends `description_bytes`: the length in bytes of the `description` in the front matter, at most 100,000. It does not send the description text. When the front matter has no description, the client does not send the field.
- The client also sends `body_bytes`: the length in bytes of the text of `SKILL.md` after the front matter, at most 1,000,000. When the file has no front matter, the client counts the full file. The client does not send the text. When the text is empty, the client does not send the field.
- The client and the server keep at most 100 project and personal skills and 100 plugin skills for each session start, sorted by name. They remove control characters and keep at most 64 characters of each name. 64 characters is the limit of a skill name in the Agent Skills format.
- The client always sends the list, also when it is empty. So Geared can tell a person without skills from an older client.
- Older clients sent one hash of the skill names. Geared still accepts that form, and it does not count those sessions as installed skills. For the configuration fingerprint, which the rollout reach of Changes reads, Geared makes the same hash from the list. When a skill folder has another name in its front matter, or a skills folder has files that are not skills, the fingerprint changes once after the update of the client.
- The skills of Claude Code itself are not in the list. The page shows them as "Not in a list" when people run them.

### Skill runs

Claude Code reports a run of a skill in three ways. Geared reads all three and counts a session once for each skill:

- The `skill_activated` event, with `skill.name`. Claude Code sends it for the Skill tool and for a slash command.
- A `tool_result` of the Skill tool, with `skill_name` in `tool_parameters`. The Claude Code monitoring documentation describes this key. See the synthetic example in `test/support/fixtures/claude_skill_logs.json`.
- A prompt with `command_source` `custom` and a `command_name`, for a slash command. A command of `.claude/commands` has the same source, so a command counts only when a skill list has its name.

Without `OTEL_LOG_TOOL_DETAILS=1`, Claude Code sends a placeholder (`custom_skill`) instead of the name of a skill of a person, a project or a plugin. The page counts these runs as runs without a name. A slash command with the placeholder `custom` does not count, because it can be a command that is not a skill.

### The page

- **Adoption by team:** for each skill and team, the share of the active people of the team who ran the skill in the period, with a line of the weekly share over the last 8 weeks.
- **Installed and used:** for each skill, the people who have it installed and the people who ran it. A skill that people installed and nobody ran shows "Not used". Only people whose client sent a list count as installed. The page says how many of the active people did.
- **Installed overhead:** the agent puts one line for each installed skill in every request. The cost of a skill counts its line in each request that is not an overhead request, at the cache read price. The size of the line is `listed_bytes` from the context sizes of the session (`geared_context`, see "The Geared client"). A session without context sizes, or whose context sizes list no skill, uses `description_bytes` of its skill list. Claude Code cuts a description at 1,536 characters, so a Claude Code description counts at most 1,536 bytes. Codex cuts at other sizes, so its description counts whole.
- **Lifecycle:** for each skill, the first time Geared saw it, the week with the most people who ran it, and the last run, from the last 13 weeks.
- **Sessions with the skill against other sessions:** the interactive Claude Code sessions of the period that ran the skill, against the sessions of the same teams that did not. Each team of the other sessions has the weight of its share of the skill sessions. The page shows the difference in Leverage (deliveries per human hour) and Cost (token cost per delivery) in percent, with a 90% band. A delivery is a merged pull request with the session as its first link, in the period. A metric needs 30 sessions and 10 deliveries on each side, else the page shows "Too few sessions". The sessions with a skill can have other tasks, so a difference is not a cause.
- **Skills of each person:** the installed skills, the runs and the installed skills without a run. Leads and admins see each person. A member sees only their own row.

## MCP servers

The toolset page (`/toolset?kind=mcp`) shows which MCP servers people have installed, which servers they use, how often the calls fail and how often the servers fail to connect.

- **Installed:** at each `SessionStart`, the Geared client for Claude Code sends the names of the MCP servers (see "The Geared client"). The servers in the context sizes (`geared_context`) of a turn end or a session end are a list too, for Claude Code and Codex, because the agent lists each of these servers to the model. So a server of a plugin or a claude.ai connector counts as installed. Codex has no list at the session start, so for Codex the context sizes are the only list. A person has a server installed when a list of the period, at most 13 weeks back from its end, names it. Only Claude Code and Codex send the lists, so a filter on another agent shows no installed server. Only people whose client sent the list count, and the page says how many people did.
- **Used:** a person used a server when a session of the person has a call of a tool `mcp__<server>__<tool>`. The calls of a tool in a session are the larger of the OpenTelemetry calls and the hook calls. The hooks send the tool name also without `OTEL_LOG_TOOL_DETAILS=1`. Claude Code sends one hook row for each call, so a call does not count two times. Codex calls MCP tools from the code of an `exec` call, so its hooks and its OpenTelemetry name the tool `exec`. Geared writes one hook row for each MCP tool in `mcp_tools` of the call, and these rows are the Codex MCP calls. The failures come from OpenTelemetry only. The MCP rows of an `exec` call have no sizes, because the sizes belong to the `exec` call. So "what fills the context" on `/context` does not show them: it counts only calls with a size.
- **Names:** Claude Code changes each character of a server name that is not a letter, a digit, `_` or `-` to `_` in the tool names. Codex also changes `-` to `_`. Geared compares the names with `-` as `_` on both sides, so `my-notes` of Claude Code and `my_notes` of Codex are one server, which the page shows as `my_notes`. Geared changes the other characters of the names of the lists the same way, so `claude.ai Granola` in a list is the server `claude_ai_Granola` of the calls. A name can then hold `__`: `Linear (prod)` becomes `Linear__prod_`. So the server of a tool is the longest listed name that the tool name starts with, and the part before the next `__` only when no listed name matches. A tool name gets its server part from this rule too, so `mcp__my-notes__search` and `mcp__my_notes__search` are one tool, `mcp__my_notes__search`. The server rows, the tool rows, the last use and the session and failure links group and compare this one name. A link with the server `my-notes` or the tool `mcp__my-notes__search` finds the same sessions. The toolset, the sessions links, the tool failures and the practices page use this one rule.
- **Not used:** a server that people installed and no person used. **Not in a list:** a server that people used and no list names, for example a server of a plugin.
- **Failed to connect:** Claude Code logs the OpenTelemetry event `mcp_server_connection` when a server connects, disconnects or fails to connect. The column counts the events with the status `failed` in the period, and shows the people of these sessions. A server that never connects has no calls, so it can have a row with 0 calls. Claude Code sends the server name only with `OTEL_LOG_TOOL_DETAILS=1`. The page counts the failures without a name apart. Geared keeps the error code and drops the error message, because the message is free text. Only Claude Code sends this event.
- **Last used:** the last hour with a call, from the 13 weeks before the end of the period. The tools table (`/toolset`) has the same column with the same rule.
- **Practices:** the practices page compares the sessions that used each MCP server with the sessions that have the server in a list and did not use it. It shows the delivery rate, the cost per change and the human time per delivery, with the same gate as the other rows: 30 sessions and 10 delivered changes on each side. A session without the server in a list is on neither side.
- **Context cost:** the tools of a server take space in every request. For each session with context sizes (`geared_context`), Geared counts `listed_bytes` and `loaded_bytes` of the server in each request of the period that is not an overhead request, at the cache read price of the model of the request. A tool that the agent lists by name only (`deferred`) counts its name. A loaded definition counts in every request, also in the requests before it loaded, because the context sizes do not say when it entered. So the loaded part is an upper bound. The column shows "–" for a server without context sizes. When no session of the period sent context sizes, the page says so.
- **Not used finding:** the toolset page says how many installed skills, MCP servers and plugins ran 0 times in the period, and what they cost in context: the line of each skill in every request (see "Skills") and the context cost of each server. A plugin counts only when Geared can see a use of it, and it has no cost of its own: its skills and MCP servers are in the counts. When no unused skill or server has a size, the finding says that the cost is not known. The home findings and the digest show it only when the skills and the servers cost $1 or more together, as the other cost findings. "Not used" means that nobody used the server, the same rule as for skills.

## Plugins

The toolset page (`/toolset?kind=plugin`) shows which Claude Code plugins people have installed and which plugins they use.

- **Installed:** at each `SessionStart`, the Geared client for Claude Code sends the plugins that `enabledPlugins` turns on, as `name@marketplace` (see "The Geared client"). A person has a plugin installed when a list of the period, at most 13 weeks back from its end, names it. Only Claude Code sends this list. Codex, Gemini CLI, Cursor and OpenCode send no plugin list. Only people whose client sent the list count, and the page says how many people did.
- **Used:** the data does not name the plugin of a skill run or a tool call, so Geared links them by name. A person used a plugin when a skill of the plugin ran, which Claude Code names `plugin:skill`, or when a tool of an MCP server of the plugin had a call, which Claude Code names `mcp__plugin_<plugin>_<server>__<tool>`. The plugin name is the part of the plugin key before `@`. When two plugin names match, the longest name wins. A plugin whose own name differs from its key does not match. The skill names need `OTEL_LOG_TOOL_DETAILS=1` (see "Skill runs").
- **Not used:** a plugin that people installed and no person used. The badge shows only for a plugin that Geared can see: a plugin with a skill in a skill list, an MCP server in a list of MCP servers, or a use in the last 13 weeks. **Not seen:** a plugin with none of these. A plugin with only commands, agents or hooks is always "Not seen", because the data does not link these to the plugin.
- **Last used:** the last hour with a use, from the 13 weeks before the end of the period.

## Subagents

The toolset page (`/toolset?kind=subagent`) shows the token cost of each type of subagent.

- **Type:** the type of the subagent requests in OpenTelemetry, for example `Explore`. A custom agent has its own row when Claude Code sends its name in `agent.name`, as 2.1.335 does. Requests that say only `custom` share the row `custom`.
- **Token cost, requests and tokens:** the requests of the subagent thread. **Share of session token cost:** the token cost of the type, divided by the total token cost of the sessions that used it.
- **Runs:** the starts of the type in the `SubagentStart` hook. **Cost per run:** the token cost of the type in the sessions that sent this hook, divided by the runs. A session without the hook stays out of the cost per run.
- **Cache read share:** the cache read tokens of all input tokens.
- A number of sessions opens the sessions that used the type.

## Interactive and autonomous sessions

Geared marks each session as interactive (a person works in it) or autonomous (an agent runs alone, for example `claude -p`, `codex exec`, an Agent SDK app or a CI job). One function, `Geared.Analytics.Modes.classify/1`, applies the rule in this order:

1. A person acted in the session: the session is interactive. Claude Code measured human active time (`active_time` of type `user`), or a person answered a permission prompt by hand.
2. The agent says that it runs without its terminal UI: the session is autonomous.
   - Claude Code sends `query_source` `sdk` on each model request from `claude -p` and the Agent SDK. The terminal UI sends `repl_main_thread`.
   - Codex sends `originator` and `service.name` `codex_exec` from `codex exec`. The terminal UI sends `codex-tui` and `codex_cli_rs`.
   - Cursor sends `is_background_agent` `true` in its session hooks for a background agent.
3. Without a signal, the session is interactive.

Geared reads the mode from the stored attributes, so the rule also works for rows that arrived earlier. Synthetic examples show the signals for Claude Code 2.1.332 and Codex 0.171.0 in `test/support/fixtures`.

Limits:

- `terminal.type` does not show the mode. `claude -p` sends the type of the terminal that started it.
- Hook rows have no mode signal, except the Cursor background agent. A Cursor, OpenCode or Gemini CLI session is interactive, unless an OpenTelemetry marker or the Cursor flag says otherwise.
- A person who types into an Agent SDK app, with no human active time and no approvals by hand, shows as autonomous.
- Geared does not use the number of prompts. A Codex terminal session can start an internal thread with its own prompt, and a script can send many prompts.

Human attention counts only interactive sessions: the prompts, the short prompts, the waits, the agent hours and the human hours. A script that sends prompts to `claude -p` does not add human prompts.

Leverage counts only the merged changes of interactive sessions. An autonomous session has no human time, so its changes would make Leverage too high. The Leverage sentence names the changes of autonomous sessions apart. The overview and the person page show the sessions, the token cost and the merged changes of each mode.
