# Context cost of Model Context Protocol (MCP) tools and skills in Claude Code

These measurements apply to the client versions below. The proposed calculation reflects the experiment. See the [agent guide](../agents.md) for current data collection.

Date: 2026-12-03. Claude Code 2.1.332 and 2.1.335, model Sonnet 5.5, `claude -p` in a scratch project. A test MCP server (stdio, written for the spike) had 3 tools with descriptions of 200, 2,000 and 6,000 characters. A second configuration added 80 tools of 2,000 characters each (83 tools, 168,200 characters). The project had test skills with descriptions of 120, 1,500, 3,000 and 6,000 characters. Each configuration ran with `ENABLE_TOOL_SEARCH=true` and `ENABLE_TOOL_SEARCH=false`. The two versions gave the same results.

## Results

1. Tool search defers MCP tools only above a size threshold. With 3 small tools, Claude Code sent all definitions in full, also with tool search on. With 83 tools, tool search deferred all of them.
2. A deferred tool sends only its name. The transcript has one `attachment` of type `deferred_tools_delta` with `addedNames` (the full `mcp__<server>__<tool>` names). The `rendered` field of the same line holds the exact text that goes into the context: a `<system-reminder>` with a fixed header of about 290 bytes and one name per line. For 83 tools the text was 1,620 bytes. This text stays in the conversation, so it is read on every later request.
3. A search loads the full definition. `ToolSearch` returned a `tool_reference`. From the next request on, the tool definition goes to the model with `defer_loading: true`, and a `deferred_tools_record` attachment stores the loaded definitions in `entries`.
4. The loaded definition of a deferred tool is not shortened: the 6,000-character description arrived whole (6,234 bytes with the schema).
5. A tool that is not deferred has its description cut at 4,096 characters plus `… [truncated]`. The 6,000-character description arrived as 4,109 characters.
6. With tool search off, all 83 definitions went on every request: 179,285 bytes. The session cost $0.196, against $0.038 with tool search on (2.1.335).
7. The transcript has a line of type `api-request-shape` with `shape.tools`: the exact tool list of the request, with each description, schema and `defer_loading` flag. Claude Code writes it once for each different tool list (`shapeHash`), not for each request.
8. Skills: the `skill_listing` attachment holds one line `- <name>: <description>` for each skill, and its `rendered` field holds the context text. A description longer than 1,536 characters is cut to 1,536 characters, the last one being `…`. A 1,500-character description arrived whole.
9. A skill run puts the body of SKILL.md in the context as a user message (3,528 bytes for the test skill).

## Proposed calculation

- Listed bytes of a server: with tool search on and the tool deferred, the length of each `mcp__<server>__<tool>` name plus 1, from `deferred_tools_delta.addedNames` (and `removedNames`, `readdedNames`). With the tool not deferred, the bytes of its definition in `api-request-shape`, with the 4,096-character cut.
- Loaded bytes of a server: the bytes of the definitions in `deferred_tools_record.entries`, counted from the request where they enter.
- Skills: the listed bytes are the `skill_listing` line of the skill, with the 1,536-character cut. `Skills.overhead/1` today uses `description_bytes` from the SKILL.md front matter, so it must cap the description at 1,536 characters.
- The client reads only names and byte lengths from the transcript. It sends no description, schema or other text.

## Codex

Codex CLI 0.171.0, `codex exec --ignore-user-config --disable hooks`, with the test server from `-c mcp_servers.spike.*` flags. The same skills were in `.agents/skills`. Two runs: 3 tools and 83 tools.

1. Codex does not list MCP tools. It lists each MCP server once, in the `<tools>` block of the first developer message: `- mcp__<server>: <server instructions>`. The rollout line of type `world_state` has the same data in `payload.state.tools`, a map from `mcp__<server>` to the instructions text. With 3 tools and with 83 tools, the developer message had the same size (27,002 bytes).
2. The model finds tools with code. It runs the `exec` tool (a `custom_tool_call` with JavaScript) that filters `ALL_TOOLS`. The definitions that match come back in the `custom_tool_call_output` as JSON text with `name` and `description`, and from then on they are in the context. A direct call such as `tools.mcp__spike__gamma({x: 1})` without a search loads no definition.
3. An MCP call in this mode is part of an `exec` call. The rollout and the hooks show the tool name `exec`, not `mcp__<server>__<tool>`. Geared does not see Codex MCP calls by name today.
4. Skills: one line `- <name>: <description> (file: <path>)` for each skill in the developer message and in `world_state.payload.state.host_skills.body`. Codex cuts long descriptions: each line of the 1,500-, 3,000- and 6,000-character skills was 1,019 bytes.
5. Codex hooks send `transcript_path` on `Stop` and `SessionEnd`, the same as Claude Code. The path is the rollout file in `~/.codex/sessions/`.

Rule for Codex: listed bytes of a server = the byte length of its line `- mcp__<server>: <instructions>`, from the latest `world_state`. Listed tools = 0 (Codex does not list them). Loaded bytes = the byte length of each `{"name":"mcp__<server>__<tool>", ...}` object in `exec` outputs. Skills: the byte length of each skill line.

## Live capture

Date: 2026-12-03. Claude Code 2.1.335 and geared-cli 0.2.0, `claude -p` in a scratch project with the 83-tool test server, a project skill and a custom agent `notes-checker`. The hooks and OpenTelemetry went to a local capture server. The sample in `test/support/fixtures/claude_mcp_capture.json` uses example identifiers and account details. Its timestamps preserve the intervals between events.

1. Hooks: `PostToolUse` has the full name `mcp__spike__gamma` and a field `mcp_server`. A hook from a subagent also has `agent_id` and `agent_type`.
2. OpenTelemetry: `tool_result` and `tool_decision` have the tool name `mcp_tool`. With `OTEL_LOG_TOOL_DETAILS=1`, `tool_parameters` has `mcp_server_name` and `mcp_tool_name`. Geared makes the same name from the hook and from OpenTelemetry.
3. Custom agent: the hooks send `agent_type: "notes-checker"`. The requests of the subagent have `query_source: "agent:custom"` and `agent.name: "notes-checker"`, so the toolset page shows the real name.
4. `geared_context` at the end of each turn: server `spike`, 83 listed tools, 1 loaded tool, 1,333 listed bytes, 6,215 loaded bytes, deferred.
5. OpenTelemetry also sends `mcp_server_connection` with `status` (`connected`, `disconnected`), `transport_type`, `server_name` and `duration_ms`. Geared stores it as the event kind `mcp_connection` (6ee8707), and the toolset page shows the failed connections of each server.

Codex 0.171.0, `codex exec` without hooks:

6. With `-c mcp_servers.spike.default_tools_approval_mode="approve"`, the MCP calls succeed. One `exec` call ran `tools.mcp__spike__gamma({x: 1})` and `tools.mcp__spike__alpha({x: 2})`.
7. The client read the rollout: server `spike` with 46 listed bytes, 2 loaded tools and 6,679 loaded bytes. The rollout also lists the built-in apps of Codex as servers, for example `mcp__codex_apps__github`. Geared shows each one as an MCP server, for example `codex_apps__github`.

## Not checked

- The exact tool search threshold of Claude Code.
- The Codex hook payload of an `exec` call. Codex runs a new hook only after the person trusts it in `/hooks`, so the live capture below ran Codex without hooks.
- Plugin-provided MCP servers and servers that fail to connect (`failedMcpServers`, `pendingMcpServers` in the delta).
