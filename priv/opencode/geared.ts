// Geared plugin for OpenCode. It sends the same events as the Claude Code
// and Codex hooks to the Geared client (`geared hook`), which queues them
// and sends them to the Geared server with retries.
//
// - When a person sends a prompt: the prompt, as a UserPromptSubmit event.
//   The client keeps only its length and fixed features, never its text, so
//   OpenCode sessions get turns and human hours.
// - After a shell command: the command and its output. The client keeps only
//   `git commit` and `gh pr create`.
// - When a session goes idle: the end of a turn.
// - When an assistant message finishes: its tokens and cost (a Usage event).
//
// Set GEARED_SERVER (for example http://localhost:4000) and, optionally,
// GEARED_TEAM. Put this file in ~/.config/opencode/plugins/.
//
// Written from the OpenCode plugin documentation. Not tested yet.

import { spawn } from "node:child_process"

const server = process.env.GEARED_SERVER ?? "http://localhost:4000"
const team = process.env.GEARED_TEAM
const token = process.env.GEARED_TOKEN

function send(event: Record<string, unknown>) {
  const args = ["hook", "--agent", "opencode", "--server", server]
  if (team) args.push("--team", team)
  if (token) args.push("--token", token)

  try {
    const child = spawn("geared", args, { stdio: ["pipe", "ignore", "ignore"] })
    child.on("error", () => {})
    child.stdin.end(JSON.stringify(event))
  } catch {
    // Without the client, OpenCode works as before.
  }
}

function shell(sessionID: string, callID: string, command: string, output: unknown) {
  send({
    session_id: sessionID,
    tool_use_id: callID,
    hook_event_name: "PostToolUse",
    tool_input: { command },
    tool_response: { output },
  })
}

// The prompt of a person. OpenCode runs these hooks only for messages that a
// person sends, so the origin is human. The message ID makes a second send
// of the same prompt a duplicate that Geared ignores.
function prompt(sessionID: string, messageID: string | undefined, text: string) {
  send({ session_id: sessionID, prompt_id: messageID, hook_event_name: "UserPromptSubmit", prompt: text })
}

function textOf(parts: any): string {
  return (Array.isArray(parts) ? parts : [])
    .filter((p: any) => p?.type === "text" && !p?.synthetic)
    .map((p: any) => p.text ?? "")
    .join("\n")
}

function usage(sessionID: string, messageID: string, model: unknown, tokens: unknown, cost: unknown) {
  send({ session_id: sessionID, hook_event_name: "Usage", message_id: messageID, model, tokens, cost })
}

// OpenCode 1.x: `chat.message`, `tool.execute.after` and the event stream.
export const GearedPlugin = async () => ({
  "chat.message": async (input: any, output: any) => {
    prompt(input.sessionID, input.messageID ?? output?.message?.id, textOf(output?.parts))
  },
  "tool.execute.after": async (input: any, output: any) => {
    if (input.tool === "bash") {
      shell(input.sessionID, input.callID, input.args?.command ?? "", output?.metadata?.output ?? output?.output)
    } else {
      // The client keeps only the tool name and the sizes.
      send({
        session_id: input.sessionID,
        tool_use_id: input.callID,
        hook_event_name: "PostToolUse",
        tool_name: input.tool,
        tool_input: input.args,
        tool_response: output?.output,
      })
    }
  },
  event: async ({ event }: any) => {
    if (event.type === "session.idle") {
      send({ session_id: event.properties?.sessionID, hook_event_name: "session.idle" })
    }

    const part = event.properties?.part
    if (event.type === "message.part.updated" && part?.type === "step-finish") {
      usage(part.sessionID, `${part.messageID}:${part.id}`, undefined, part.tokens, part.cost)
    }
  },
})

// OpenCode 2.x: `Plugin.define` with the session prompt hook, a tool hook and
// the event stream. The docs list no turn end for 2.x, so the plugin sends
// `session.idle` when the stream has it. Without it, a turn ends at the last
// event before the next prompt.
export default {
  id: "geared",
  setup(ctx: any) {
    ctx.session.hook("prompt", (e: any) => {
      prompt(e.sessionID, e.messageID, e.prompt?.text ?? "")
    })

    ctx.tool.hook("execute.after", (e: any) => {
      if (e.tool === "shell") {
        shell(e.sessionID, e.id, e.input?.command ?? "", e.result?.output)
      } else {
        send({
          session_id: e.sessionID,
          tool_use_id: e.id,
          hook_event_name: "PostToolUse",
          tool_name: e.tool,
          tool_input: e.input,
          tool_response: e.result,
        })
      }
    })

    ctx.event.subscribe((event: any) => {
      if (event.type === "session.idle") {
        send({ session_id: event.sessionID ?? event.properties?.sessionID, hook_event_name: "session.idle" })
      }

      if (event.type === "session.step.ended") {
        usage(event.sessionID, `${event.sessionID}:${event.id ?? Date.now()}`, event.model, event.tokens, event.cost)
      }
    })
  },
}
