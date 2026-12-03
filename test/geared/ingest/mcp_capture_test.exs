defmodule Geared.Ingest.McpCaptureTest do
  use Geared.DataCase, async: true

  import Ecto.Query

  alias Geared.Activity.Event
  alias Geared.Analytics.{Mcp, Subagents}
  alias Geared.Ingest

  # test/support/fixtures/claude_mcp_capture.json: one real `claude -p`
  # session of Claude Code 2.1.335 with geared-cli 0.2.0, 2026-12-03. The
  # session ran a project skill, found `mcp__spike__gamma` with tool search
  # (a test MCP server with 83 tools), called it, and started the custom
  # agent `notes-checker`, which called the tool again. The fixture keeps
  # the OpenTelemetry logs of the MCP calls, the requests and the subagent,
  # and every hook body that the client sent. The account fields are fake.
  @capture "test/support/fixtures/claude_mcp_capture.json" |> File.read!() |> Jason.decode!()

  defp filters do
    until = DateTime.utc_now()
    %{since: DateTime.add(until, -30 * 86_400), until: until, teams: :all}
  end

  # Moves the capture so that its last event is one minute ago.
  defp ingest_capture do
    nanos =
      for body <- @capture["logs"],
          %{"scopeLogs" => scopes} <- body["resourceLogs"],
          %{"logRecords" => records} <- scopes,
          record <- records,
          do: String.to_integer(record["timeUnixNano"])

    last = Enum.max(nanos)
    shift = System.os_time(:nanosecond) - 60_000_000_000 - last
    shift_nanos = &to_string(String.to_integer(&1) + shift)

    for body <- @capture["logs"] do
      body
      |> update_in(
        ["resourceLogs", Access.all(), "scopeLogs", Access.all(), "logRecords", Access.all()],
        &Map.update!(&1, "timeUnixNano", shift_nanos)
      )
      |> then(&Ingest.ingest("logs", &1))
    end

    for %{"headers" => headers, "body" => body} <- @capture["hooks"] do
      millis = String.to_integer(headers["x-geared-time"]) + div(shift, 1_000_000)
      Ingest.hook(body, %{headers | "x-geared-time" => to_string(millis)})
    end
  end

  test "an MCP call has one name in OpenTelemetry and in the hooks" do
    ingest_capture()

    tools =
      from(e in Event,
        where: e.kind in ["tool_result", "tool_size"],
        group_by: [e.kind, fragment("?->>'tool'", e.data)],
        select: {e.kind, fragment("?->>'tool'", e.data), count()}
      )
      |> Repo.all()
      |> Enum.sort()

    assert tools == [
             {"tool_result", "Agent", 1},
             {"tool_result", "Skill", 1},
             {"tool_result", "ToolSearch", 1},
             {"tool_result", "mcp__spike__gamma", 2},
             {"tool_size", "Agent", 1},
             {"tool_size", "Skill", 1},
             {"tool_size", "ToolSearch", 1},
             {"tool_size", "mcp__spike__gamma", 2}
           ]

    page = Mcp.page(filters())

    assert [%{server: "spike", calls: 2, people: 1, installed: 1, context_cost: cost}] =
             page.servers

    assert cost > 0
    assert page.context_sessions == 1
  end

  test "a custom agent keeps its name in OpenTelemetry and in the hooks" do
    ingest_capture()

    assert [%{agent_type: "notes-checker", runs: 1, requests: 2}] = Subagents.rows(filters())
  end
end
