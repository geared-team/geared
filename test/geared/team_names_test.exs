defmodule Geared.TeamNamesTest do
  @moduledoc "Team names that differ only in case or in spaces at the ends are one team."

  # The rollup job holds a lock for all rollup writes until the end of the
  # test transaction, so this test does not run at the same time as others.
  use Geared.DataCase, async: false

  import Ecto.Query
  alias Geared.{Accounts, Analytics, Ingest, Repo, Rollups}
  alias Geared.Activity.Event
  alias Geared.Analytics.{Health, Query}

  Code.require_file("priv/repo/migrations/20261201160004_trim_team_names.exs")
  alias Geared.Repo.Migrations.TrimTeamNames

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One priced request of `email` in session `session` under `team`.
  defp request(session, email, team, at, cost) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("user.email", email),
                    attr("request_id", session),
                    attr("model", "claude-opus-5-5"),
                    attr("cost_usd", to_string(cost))
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp teams_of_events do
    from(e in Event,
      where: e.kind == "request",
      select: fragment("?->>'team.name'", e.attributes),
      order_by: e.time
    )
    |> Repo.all()
  end

  test "a new row stores the team name without the spaces at its ends" do
    at = DateTime.add(DateTime.utc_now(), -3600)
    request("t-1", "ana@acme.com", "Growth ", at, 1.0)
    request("t-2", "bob@acme.com", "   ", DateTime.add(at, 60), 1.0)

    Ingest.hook(%{"session_id" => "t-1", "hook_event_name" => "Stop"}, %{
      "x-geared-agent" => "claude_code",
      "x-geared-team" => " Growth "
    })

    assert teams_of_events() == ["Growth", nil]

    assert Repo.one(from e in Event, where: e.source == "hook", select: e.attributes["team.name"]) ==
             "Growth"
  end

  test "the team filter and the team list treat names that differ only in case as one team" do
    at = DateTime.utc_now() |> DateTime.add(-2 * 86_400) |> Rollups.floor_hour()
    request("g-1", "ana@acme.com", "growth", at, 1.0)
    request("g-2", "bob@acme.com", "Growth", DateTime.add(at, 600), 2.0)
    request("g-3", "cid@acme.com", "Growth ", DateTime.add(at, 1200), 4.0)
    request("d-1", "dan@acme.com", "data", DateTime.add(at, 1800), 8.0)

    all = %{since: DateTime.add(at, -3600), until: DateTime.utc_now(), person: nil, agent: nil}
    growth = Map.put(all, :teams, ["growth"])
    all = Map.put(all, :teams, :all)

    # "Growth" has two sessions and "growth" one, so the list shows "Growth".
    assert Analytics.teams() == ["data", "Growth"]

    assert Repo.aggregate(Query.access(Event, growth), :count) == 3
    assert Repo.aggregate(Query.access(Event, %{growth | teams: ["GROWTH"]}), :count) == 3

    people = growth |> Health.rows() |> Enum.map(& &1.person) |> Enum.sort()
    assert people == ["ana@acme.com", "bob@acme.com", "cid@acme.com"]

    assert Enum.all?(Health.rows(growth), &(&1.teams == ["Growth"]))

    # The breakdowns show one row with the most used spelling, the same from
    # the raw rows and from the rollups.
    for run <- [false, true] do
      if run, do: assert(Rollups.run() == 4)

      assert Analytics.cost_by_team(growth) == [{"Growth", 7.0}]
      assert Map.new(Analytics.cost_by_team(all)) == %{"Growth" => 7.0, "data" => 8.0}
    end

    # Once an admin made the team, the breakdowns show its name.
    {:ok, _} = Accounts.create_team(%{name: "GROWTH"})
    assert Analytics.teams() == ["data", "GROWTH"]
    assert %{"GROWTH" => 7.0, "data" => 8.0} == Map.new(Analytics.cost_by_team(all))
    assert Enum.all?(Health.rows(growth), &(&1.teams == ["GROWTH"]))

    assert {:error, changeset} = Accounts.create_team(%{name: "growth"})
    assert "has already been taken" in errors_on(changeset).name
  end

  test "the migration trims the stored team names, and a name of only spaces becomes no team" do
    at = DateTime.utc_now() |> DateTime.add(-2 * 86_400) |> Rollups.floor_hour()
    request("m-1", "ana@acme.com", "growth", at, 1.0)
    request("m-2", "bob@acme.com", "data", DateTime.add(at, 60), 1.0)
    assert Rollups.run() == 2

    # The rows as Geared stored them before it trimmed at ingest.
    for {session, team} <- [{"m-1", "growth \r\n"}, {"m-2", " \t "}] do
      Repo.query!(
        "UPDATE events SET attributes = jsonb_set(attributes, '{team.name}', to_jsonb($2::text)) WHERE session_id = $1",
        [session, team]
      )

      Repo.query!("UPDATE session_facts SET team = $2, otel_team = $2 WHERE session_id = $1", [
        session,
        team
      ])

      Repo.query!("UPDATE session_hours SET team = $2 WHERE session_id = $1", [session, team])
    end

    Enum.each(TrimTeamNames.statements(), &Repo.query!/1)

    assert teams_of_events() == ["growth", nil]

    assert Repo.query!("SELECT session_id, team, otel_team FROM session_facts ORDER BY 1").rows ==
             [["m-1", "growth", "growth"], ["m-2", nil, nil]]

    assert Repo.query!("SELECT DISTINCT session_id, team FROM session_hours ORDER BY 1").rows ==
             [["m-1", "growth"], ["m-2", nil]]
  end
end
