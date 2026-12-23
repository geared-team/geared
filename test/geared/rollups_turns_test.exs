defmodule Geared.RollupsTurnsTest do
  use Geared.DataCase, async: true

  alias Geared.Activity.Event
  alias Geared.Rollups

  defp event(ms, kind, data \\ %{}, session \\ "main") do
    Repo.insert!(%Event{
      session_id: session,
      time: DateTime.add(~U[2026-11-23 00:00:00.000000Z], ms, :millisecond),
      agent: "claude_code",
      source: "hook",
      name: kind,
      kind: kind,
      attributes: %{},
      data: data
    })
  end

  defp turns do
    columns = Enum.join(Rollups.columns("session_turns"), ", ")
    sql = Rollups.build("session_turns", "session_id IN ('main', 'child')")

    Repo.query!("""
    SELECT session_id, own_length, agent_prompts, end_status, previous_status, command_name
    FROM (#{sql}) turns(#{columns}) ORDER BY session_id, started_at
    """).rows
  end

  test "a start moves to the next prompt only when the delay is less than two seconds" do
    event(0, "turn_start", %{own_length: 1})
    event(1999, "prompt")
    event(2500, "prompt")
    event(3000, "turn_start", %{own_length: 2})
    event(5000, "prompt")
    event(6000, "turn_start", %{own_length: 3})
    event(7999, "prompt")
    event(9000, "prompt")
    event(9500, "turn_start", %{own_length: 4})

    assert [
             ["main", "1", 0, nil, nil, nil],
             ["main", "2", 0, nil, nil, nil],
             ["main", nil, 0, nil, nil, nil],
             ["main", "3", 0, nil, nil, nil],
             ["main", "4", 0, nil, nil, nil]
           ] = turns()
  end

  test "a stop precedes a simultaneous prompt and a missing stop marks an interruption" do
    Repo.query!("INSERT INTO session_facts (session_id, agent) VALUES ('main', 'claude_code')")
    event(0, "prompt")
    event(1000, "turn_end")
    event(1000, "prompt")
    event(1000, "turn_start", %{own_length: 7})
    event(4000, "prompt")

    assert [
             ["main", nil, 0, "completed", nil, nil],
             ["main", "7", 0, "interrupted", "completed", nil],
             ["main", nil, 0, nil, "interrupted", nil]
           ] = turns()
  end

  test "prompt IDs link commands to human starts and exclude child sessions" do
    Repo.query!("INSERT INTO session_facts (session_id, root) VALUES ('child', 'main')")
    event(0, "turn_start", %{prompt_id: "a", own_length: 5})
    event(100, "turn_start", %{prompt_origin: "agent", own_length: 8})
    event(200, "turn_start", %{prompt_id: "b", own_length: 6})
    event(300, "prompt", %{prompt_id: "a", command_name: "review", command_source: "user"})
    event(400, "turn_start", %{own_length: 9}, "child")

    assert [
             ["main", "5", 1, nil, nil, "review"],
             ["main", "6", 0, nil, nil, nil]
           ] = turns()
  end
end
