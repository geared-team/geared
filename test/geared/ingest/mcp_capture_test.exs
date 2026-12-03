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

  test "a connect and a disconnect of a server are not failures" do
    ingest_capture()

    rows =
      from(e in Event,
        where: e.kind == "mcp_connection",
        order_by: e.time,
        select: {fragment("?->>'status'", e.data), fragment("?->>'server'", e.data)}
      )
      |> Repo.all()

    assert rows == [{"connected", "spike"}, {"disconnected", "spike"}]

    assert [%{server: "spike", connect_failures: 0, connect_people: 0}] =
             Mcp.page(filters()).servers

    assert Mcp.connection_failures(filters()) == %{}
  end

  # The resource and the connect record of the capture, with the status
  # `failed`, another session and `changes` to the attributes.
  defp failed_connection(session, changes) do
    [body | _] = @capture["logs"]
    [resource] = body["resourceLogs"]

    record =
      for %{"scopeLogs" => scopes} <- [resource],
          %{"logRecords" => records} <- scopes,
          r <- records,
          r["body"]["stringValue"] == "claude_code.mcp_server_connection",
          do: r

    record = hd(record)

    changes = Map.merge(%{"status" => "failed", "session.id" => session}, changes)

    attributes =
      record["attributes"]
      |> Enum.reject(&Map.has_key?(changes, &1["key"]))
      |> Kernel.++(for {k, v} <- changes, v, do: %{"key" => k, "value" => %{"stringValue" => v}})

    nanos = to_string(System.os_time(:nanosecond) - 60_000_000_000)

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        put_in(resource, ["scopeLogs"], [
          %{
            "scope" => hd(resource["scopeLogs"])["scope"],
            "logRecords" => [
              %{record | "attributes" => attributes, "timeUnixNano" => nanos}
            ]
          }
        ])
      ]
    })
  end

  test "a failed connection counts for its server, also for a server without calls" do
    ingest_capture()

    failed_connection("fail-1", %{})
    failed_connection("fail-2", %{"server_name" => "my-notes", "error_code" => "ENOENT"})
    failed_connection("fail-3", %{"server_name" => "my-notes"})
    # Without OTEL_LOG_TOOL_DETAILS=1 the event has no server name.
    failed_connection("fail-4", %{"server_name" => nil})

    page = Mcp.page(filters())
    servers = Map.new(page.servers, &{&1.server, &1})

    assert %{calls: 2, connect_failures: 1, connect_people: 1} = servers["spike"]
    # The server part of a tool name changes `-` to `_`, so the failures
    # of `my-notes` belong to the server `my_notes`.
    assert %{calls: 0, installed: 0, connect_failures: 2, connect_people: 1} =
             servers["my_notes"]

    assert page.unnamed_connect_failures == 1

    assert Repo.one(
             from e in Event,
               where: e.session_id == "fail-2",
               select: e.data
           ) == %{
             "status" => "failed",
             "server" => "my-notes",
             "duration_ms" => 59,
             "error_code" => "ENOENT"
           }

    assert Mcp.page(%{filters() | teams: ["nobody"]}).servers == []
  end

  test "a custom agent keeps its name in OpenTelemetry and in the hooks" do
    ingest_capture()

    assert [%{agent_type: "notes-checker", runs: 1, requests: 2}] = Subagents.rows(filters())
  end
end
