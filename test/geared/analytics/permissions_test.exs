defmodule Geared.Analytics.PermissionsTest do
  use Geared.DataCase, async: true, group: :rollup_lock

  alias Geared.{Analytics, Ingest, Rollups}
  alias Geared.Analytics.{Permissions, Trim}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp decision(session, tool, at, id) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.tool_decision"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("tool_name", tool),
                    attr("decision", "accept"),
                    attr("source", "user_temporary"),
                    attr("tool_use_id", id)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp open(session, tool, at) do
    Ingest.hook(
      %{"session_id" => session, "hook_event_name" => "PermissionRequest", "tool_name" => tool},
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(at, :millisecond)}"
      }
    )
  end

  defp filters(t0),
    do: %{since: DateTime.add(t0, -3600), until: DateTime.add(t0, 3600), teams: :all, agent: nil}

  setup do
    {:ok, t0: DateTime.utc_now() |> DateTime.add(-7200) |> DateTime.truncate(:second)}
  end

  test "a prompt waits from its open to the decision, and a missing side has no wait", %{t0: t0} do
    # Opened at T and approved at T + 90 s.
    open("s1", "Bash", t0)
    decision("s1", "Bash", DateTime.add(t0, 90), "c1")
    # An approval with no open, and an open with no decision.
    decision("s1", "Edit", DateTime.add(t0, 200), "c2")
    open("s1", "Write", DateTime.add(t0, 300))

    expected = %{prompts: 3, waited: 1, wait_seconds: 90.0, no_open: 1, no_decision: 1, long: 0}

    raw = Permissions.waits(filters(t0))
    assert Map.take(raw, Map.keys(expected)) == expected
    assert raw.median_seconds == 90.0

    # The stored rows of the job give the same numbers.
    assert Rollups.run() == 1
    assert Permissions.waits(filters(t0)) == raw
  end

  test "an open pairs with one decision, the first one after it", %{t0: t0} do
    open("s1", "Bash", t0)
    decision("s1", "Bash", DateTime.add(t0, 10), "c1")
    decision("s1", "Bash", DateTime.add(t0, 20), "c2")

    assert %{prompts: 2, waited: 1, wait_seconds: 10.0, no_open: 1} =
             Permissions.waits(filters(t0))
  end

  test "an allow rule with fewer but longer waits ranks above one with more but shorter waits",
       %{t0: t0} do
    # Edit: 5 prompts of 120 s, 10 minutes. Write: 8 prompts of 10 s.
    # ExitPlanMode: 5 plan reviews of 240 s, which no allow rule removes.
    offsets = %{"Edit" => 0, "Write" => 150, "ExitPlanMode" => 75}

    for {tool, n, wait} <- [{"Edit", 5, 120}, {"Write", 8, 10}, {"ExitPlanMode", 5, 240}],
        i <- 1..n do
      at = DateTime.add(t0, i * 300 + offsets[tool])
      open("s1", tool, at)
      decision("s1", tool, DateTime.add(at, wait), "#{tool}-#{i}")
    end

    # Grep: 9 approvals without an open, so no wait time.
    for i <- 1..9, do: decision("s1", "Grep", DateTime.add(t0, i), "Grep-#{i}")

    findings = for f <- Analytics.findings(filters(t0)), f.kind == :permission, do: f

    assert Enum.map(findings, & &1.id) == [
             "permission-Edit",
             "permission-Write",
             "permission-Grep"
           ]

    assert [%{minutes: 10.0}, %{minutes: minutes}, %{minutes: nil, count: 9}] = findings
    assert_in_delta minutes, 80 / 60, 1.0e-9
  end

  test "the focus alternates time and cost findings, one of each kind" do
    f = fn kind, id, amount ->
      if kind in [:permission, :tool_failure],
        do: %{kind: kind, id: id, minutes: amount, count: 1},
        else: %{kind: kind, id: id, usd: amount}
    end

    findings = [
      f.(:permission, "allow-a", 30.0),
      f.(:permission, "allow-b", 50.0),
      f.(:tool_failure, "fail-a", nil),
      f.(:waste, "waste", 40.0),
      f.(:model_choice, "model", 90.0)
    ]

    ranked = Trim.rank(findings)

    assert Enum.map(Trim.focus(ranked), & &1.id) == ["allow-b", "model", "fail-a"]
    assert Enum.map(ranked, & &1.id) == ["allow-b", "model", "fail-a", "waste", "allow-a"]
  end
end
