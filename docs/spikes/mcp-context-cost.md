# Spike: the context cost of MCP tools and skills in Claude Code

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

## Rule for Geared

- Listed bytes of a server: with tool search on and the tool deferred, the length of each `mcp__<server>__<tool>` name plus 1, from `deferred_tools_delta.addedNames` (and `removedNames`, `readdedNames`). With the tool not deferred, the bytes of its definition in `api-request-shape`, with the 4,096-character cut.
- Loaded bytes of a server: the bytes of the definitions in `deferred_tools_record.entries`, counted from the request where they enter.
- Skills: the listed bytes are the `skill_listing` line of the skill, with the 1,536-character cut. `Skills.overhead/1` today uses `description_bytes` from the SKILL.md front matter, so it must cap the description at 1,536 characters.
- The client reads only names and byte lengths from the transcript. It sends no description, schema or other text.

## Not checked

- Codex. The spike did not run Codex, because its MCP and telemetry settings are in `~/.codex/config.toml`.
- The exact tool search threshold. It is between 3 small tools and 83 tools of 2,000 characters.
- Plugin-provided MCP servers and servers that fail to connect (`failedMcpServers`, `pendingMcpServers` in the delta).
