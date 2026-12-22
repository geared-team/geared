defmodule Geared.Analytics.AlertsTest do
  use Geared.DataCase, async: true

  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.Alerts
  alias Geared.Rollups

  defp events(id, team, times, source \\ "otel") do
    rows =
      for time <- times do
        %{
          session_id: id,
          agent: "codex",
          source: source,
          name: "test",
          attributes: %{"team.name" => team},
          time: time
        }
      end

    Repo.insert_all("events", rows)
    SessionFacts.refresh([id])
  end

  test "the baseline includes its start and excludes the quiet period, which excludes now" do
    now = ~U[2026-12-20 12:15:00.123456Z]
    quiet = DateTime.add(now, -96, :hour)
    since = DateTime.add(quiet, -7, :day)
    before = fn time -> DateTime.add(time, -1, :microsecond) end
    full = DateTime.add(since, 1, :hour)

    events("a", "web", [before.(since), since, full, full, before.(quiet), quiet, now])
    events("a", "other", [before.(now), now], "hook")
    events("b", "data", [full])
    events("c", "web", [full])
    Alerts.refresh(["c"], Rollups.floor_hour(since))
    events("c", "web", [full])
    Rollups.enqueue(["c"])

    filters = %{teams: ["WEB"], team_names: %{"web" => "Web"}}

    Repo.query!("UPDATE rollup_state SET signals_ready = false")
    raw = Alerts.sources(filters, now)

    assert [
             %{team: "Web", source: "hook", events: 0, last: last},
             %{team: "Web", source: "otel", events: 6, last: ^quiet, silent: false}
           ] = raw

    assert last == before.(now)

    Alerts.refresh(["a", "b"], Rollups.floor_hour(since))
    Repo.query!("UPDATE rollup_state SET signals_ready = true")
    Repo.query!("DELETE FROM events WHERE session_id = 'a' AND time = $1", [full])

    assert Alerts.sources(filters, now) == raw
    assert [%{events: 0}, %{team: nil, events: 7}] = Alerts.sources(%{teams: :all}, now, :org)
  end

  test "refresh replaces the first included hour and preserves older hours" do
    now = ~U[2026-12-20 12:00:00.000000Z]
    since = ~U[2026-12-13 12:00:00.000000Z]
    earlier = DateTime.add(since, -1)
    events("a", "web", List.duplicate(earlier, 49) ++ [since, since])
    Alerts.refresh(["a"], Rollups.floor_hour(earlier))

    Repo.query!("DELETE FROM events WHERE session_id = 'a'")
    events("a", "web", [since])
    Alerts.refresh(["a"], since)

    assert [%{events: 50, last: ^since, silent: true}] = Alerts.sources(%{teams: :all}, now)
  end
end
