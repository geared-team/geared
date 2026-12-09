defmodule GearedWeb.FreshnessTest do
  use Geared.DataCase, async: true

  alias Geared.Activity
  alias Geared.Activity.Event
  alias GearedWeb.Freshness

  @now ~U[2026-11-20 15:00:00.000000Z]

  defp event(at, session \\ "fresh", attributes \\ %{}) do
    Activity.insert(Event, [
      %{
        source: "import",
        source_key: "#{session}:#{DateTime.to_unix(at)}",
        agent: "claude_code",
        name: "test",
        kind: "request",
        session_id: session,
        time: at,
        data: %{},
        attributes: attributes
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

  test "work in the morning and the evening before is no work at this time of day" do
    # One session at 09:00 and 17:00 yesterday, and nothing at 15:00.
    event(DateTime.add(@now, -30 * 3600))
    event(DateTime.add(@now, -22 * 3600))
    refute Freshness.events(@now).late
    # A view is never late: one person or a small team often pauses.
    event(DateTime.add(@now, -24 * 3600), "t", %{"team.name" => "api"})
    assert Freshness.events(@now).late
    refute Freshness.events(@now, %{teams: ["api"]}).late
  end

  test "the newest event follows the team filter" do
    event(DateTime.add(@now, -3600), "w", %{"team.name" => "web"})
    event(DateTime.add(@now, -5 * 86_400), "a", %{"team.name" => "api"})

    assert Freshness.events(@now).at == DateTime.add(@now, -3600)
    assert Freshness.events(@now, %{teams: ["api"]}).at == DateTime.add(@now, -5 * 86_400)
  end

  test "a weekend without work is not a stop" do
    monday = ~U[2026-11-23 09:00:00Z]
    refute Geared.Analytics.stopped?(~U[2026-11-20 18:00:00Z], monday)
    assert Geared.Analytics.stopped?(~U[2026-11-18 18:00:00Z], monday)
  end
end
