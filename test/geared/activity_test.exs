defmodule Geared.ActivityTest do
  use Geared.DataCase, async: true

  alias Geared.Activity
  alias Geared.Activity.Event

  test "last_seen matches the grouped maxima as new pairs and older events arrive" do
    assert Activity.last_seen() == %{}

    insert_event(nil, "otel", 5)
    insert_event("codex", "otel", 3)
    insert_event("codex", "otel", 1)
    assert_last_seen()

    insert_event("codex", "hooks", 2)
    insert_event("new-agent", "otel", 4)
    insert_event("new-agent", "new-source", 4)
    assert_last_seen()
  end

  test "last_seen falls back after deletion and drops pairs when their events expire" do
    insert_event("codex", "otel", 1)
    latest = insert_event("codex", "otel", 2)
    insert_event("codex", "hooks", 3)
    assert_last_seen()

    Repo.delete!(latest)
    assert_last_seen()

    Repo.delete_all(from e in Event, where: e.time < ^latest.time)
    assert_last_seen()
  end

  defp insert_event(agent, source, seconds) do
    Repo.insert!(%Event{
      agent: agent,
      source: source,
      time: DateTime.add(~U[2026-12-01 00:00:00.123456Z], seconds),
      name: "prompt",
      attributes: %{}
    })
  end

  defp assert_last_seen do
    expected =
      from(e in Event,
        where: not is_nil(e.agent),
        group_by: [e.agent, e.source],
        select: {{e.agent, e.source}, max(e.time)}
      )
      |> Repo.all()
      |> Map.new()

    assert Activity.last_seen() == expected
  end
end
