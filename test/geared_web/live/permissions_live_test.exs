defmodule GearedWeb.PermissionsLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp codex_event(name, attrs) do
    %{
      "timeUnixNano" => "#{System.os_time(:nanosecond)}",
      "attributes" => [
        attr("event.name", name),
        attr("conversation.id", "s1") | Enum.map(attrs, fn {k, v} -> attr(k, v) end)
      ]
    }
  end

  test "suggests a rule only for a Claude Code tool with a known scope" do
    row = %{agent: "claude_code", by_user: 3}

    assert Geared.Analytics.Permissions.suggestion(
             Map.merge(row, %{tool: "Bash", command: "git status"})
           ) ==
             "Bash(git status *)"

    assert Geared.Analytics.Permissions.suggestion(Map.merge(row, %{tool: "Bash", command: nil})) ==
             nil

    assert Geared.Analytics.Permissions.suggestion(
             Map.merge(row, %{tool: "WebFetch", command: nil})
           ) ==
             "WebFetch"

    assert Geared.Analytics.Permissions.suggestion(
             %{row | by_user: 0}
             |> Map.merge(%{tool: "Edit", command: nil})
           ) == nil

    assert Geared.Analytics.Permissions.suggestion(%{
             agent: "codex",
             by_user: 3,
             tool: "exec_command",
             command: "npm test"
           }) == nil
  end

  test "counts a decision once when Codex sends two results for one call" do
    Geared.Ingest.ingest("logs", Geared.Fixtures.otlp("codex_logs"))

    filters = %{
      since: ~U[1970-01-01 00:00:00Z],
      until: ~U[2100-01-01 00:00:00Z],
      teams: :all,
      agent: nil
    }

    assert Geared.Analytics.permissions(filters) |> Enum.sum_by(& &1.automatic) == 1
  end

  test "splits the decisions by approve and reject, and by hand and by rule" do
    claude =
      for {source, decision, i} <- [
            {"user_temporary", "accept", 1},
            {"user_reject", "reject", 2},
            {"user_abort", "reject", 3},
            {"config", "reject", 4},
            {"hook", "reject", 5},
            {"config", "accept", 6}
          ] do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_decision"},
          "attributes" => [
            attr("session.id", "c1"),
            attr("tool_name", "Bash"),
            attr("decision", decision),
            attr("source", source),
            attr("tool_use_id", "t#{i}")
          ]
        }
      end

    codex = [
      codex_event("codex.tool_decision", [
        {"tool_name", "exec_command"},
        {"decision", "denied"},
        {"source", "User"},
        {"call_id", "c2"}
      ])
    ]

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => claude ++ codex}]}]
    })

    filters = %{
      since: ~U[1970-01-01 00:00:00Z],
      until: ~U[2100-01-01 00:00:00Z],
      teams: :all,
      agent: nil
    }

    sums =
      Map.new(
        ~w(by_user automatic rejected_by_user rejected_by_rule)a,
        &{&1, filters |> Geared.Analytics.permissions() |> Enum.sum_by(fn row -> row[&1] end)}
      )

    assert sums == %{by_user: 1, automatic: 1, rejected_by_user: 3, rejected_by_rule: 2}
  end

  test "shows the command of a tool call that a person approved", %{conn: conn} do
    records = [
      codex_event("codex.tool_decision", [
        {"tool_name", "exec_command"},
        {"decision", "approved"},
        {"source", "User"},
        {"call_id", "c1"}
      ]),
      codex_event("codex.tool_result", [
        {"tool_name", "exec_command"},
        {"success", "true"},
        {"call_id", "c1"},
        {"arguments", ~s({"cmd":"npm test -- --watch"})}
      ])
    ]

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]
    })

    {:ok, view, _html} = live(conn, ~p"/permissions")
    assert has_element?(view, "#permission-table td", "npm test")
    assert has_element?(view, "#permission-totals", "1")

    assert has_element?(
             view,
             "#answer-text",
             "People approved 1 tool permission prompt by hand in the last 30 days."
           )
  end

  test "the edit decisions of the telemetry show on the permissions page", %{conn: conn} do
    Geared.Ingest.ingest("metrics", Geared.Fixtures.otlp("claude_metrics"))

    {:ok, view, _html} = live(conn, ~p"/permissions?range=all")
    # One accepted edit and no rejected edit.
    assert has_element?(view, "#decisions", "100.0%")
  end
end
