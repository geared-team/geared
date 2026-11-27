defmodule GearedWeb.FreshnessTest do
  use Geared.DataCase, async: true

  alias Geared.Activity
  alias Geared.Activity.Event
  alias GearedWeb.Freshness

  @now ~U[2026-11-20 15:00:00.000000Z]

  defp event(at) do
    Activity.insert(Event, [
      %{
        source: "import",
        source_key: "fresh:#{DateTime.to_unix(at)}",
        agent: "claude_code",
        name: "test",
        kind: "request",
        session_id: "fresh",
        time: at,
        data: %{},
        attributes: %{}
      }
    ])
  end

  test "pull requests are late after two hourly syncs" do
    refute Freshness.late_pull_requests?(nil, @now)
    refute Freshness.late_pull_requests?(DateTime.add(@now, -90 * 60), @now)
    assert Freshness.late_pull_requests?(DateTime.add(@now, -121 * 60), @now)
  end

  test "events are late after a quiet hour only when people worked at that time the day before" do
    fresh = DateTime.add(@now, -10 * 60)
    quiet = DateTime.add(@now, -3 * 3600)

    refute Freshness.late_events?(fresh, true, @now)
    refute Freshness.late_events?(quiet, false, @now)
    assert Freshness.late_events?(quiet, true, @now)
    refute Freshness.late_events?(nil, true, @now)
  end

  test "the newest event and the day before decide the warning" do
    event(DateTime.add(@now, -3 * 3600))
    refute Freshness.events(@now).late

    event(DateTime.add(@now, -24 * 3600))
    data = Freshness.events(@now)
    assert data.late
    assert DateTime.compare(data.at, DateTime.add(@now, -3 * 3600)) == :eq

    event(DateTime.add(@now, -5 * 60))
    refute Freshness.events(@now).late
  end
end
