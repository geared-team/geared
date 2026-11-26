defmodule Geared.Analytics.PrivacyTest do
  # The tests set the minimum group, a global setting.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Geared.{Analytics, Ingest, Notify}
  alias Geared.Analytics.Privacy

  setup do: Geared.DataCase.min_group_size(3)

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One Claude Code session of `person` in `team` with one priced request.
  # `event` "codex.sse_event" makes it a Codex session.
  defp session(
         team,
         person,
         cost,
         at \\ DateTime.add(DateTime.utc_now(), -3600),
         event \\ "claude_code.api_request"
       ) do
    id = "#{team}-#{person}-#{System.unique_integer([:positive])}"

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => event},
                  "attributes" => [
                    attr("session.id", id),
                    attr("user.email", "#{person}@acme.com"),
                    attr("request_id", "r-#{id}"),
                    attr("cost_usd", "#{cost}"),
                    attr("event.kind", "response.completed")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    id
  end

  # A merged pull request of the session `id`, linked at `linked_at`.
  defp merged_pr(id, number, merged_at, linked_at) do
    url = "https://github.com/acme/api/pull/#{number}"

    Ingest.hook(
      %{
        "session_id" => id,
        "tool_use_id" => "t-#{id}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(linked_at)}"}
    )

    Geared.Fixtures.pull_request!(%{
      url: url,
      repo: "acme/api",
      number: number,
      state: "merged",
      opened_at: DateTime.truncate(linked_at, :second),
      merged_at: DateTime.truncate(merged_at, :second),
      closed_at: DateTime.truncate(merged_at, :second),
      synced_at: DateTime.utc_now(:second)
    })
  end

  defp filters(teams \\ :all, person \\ nil, agent \\ nil) do
    now = DateTime.utc_now()

    %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: teams,
      person: person,
      agent: agent
    }
  end

  defp codex(team, person),
    do: session(team, person, 1.0, DateTime.add(DateTime.utc_now(), -3600), "codex.sse_event")

  defp by_team(overview), do: Map.new(overview.teams, &{&1.team, &1})

  describe "breakdown/3" do
    test "a breakdown without small teams stays as it is" do
      rows = [%{team: "a", n: 1}, %{team: "b", n: 2}]
      people = %{"a" => ~w(p1 p2 p3), "b" => ~w(p4 p5 p6)}

      assert Privacy.breakdown(rows, people, fn _ -> flunk("no other row") end, nil) ==
               {rows, true}
    end

    test "one small team hides its row and the total" do
      rows = [%{team: "a", n: 1}, %{team: "b", n: 2}]
      people = %{"a" => ~w(p1 p2 p3), "b" => ~w(p4 p5)}

      assert Privacy.breakdown(rows, people, fn _ -> flunk("no other row") end, nil) ==
               {[%{team: "a", n: 1}, %{team: "b", withheld: :people}], false}
    end

    test "small teams with enough people together show as one row, and the total shows" do
      rows = [%{team: "a", n: 1}, %{team: "b", n: 2}, %{team: nil, n: 4}]
      people = %{"a" => ~w(p1 p2 p3), "b" => ~w(p4 p5), nil => ~w(p6)}

      other = fn small ->
        %{n: small |> Enum.map(&Enum.find(rows, fn r -> r.team == &1 end).n) |> Enum.sum()}
      end

      assert Privacy.breakdown(rows, people, other, nil) ==
               {[
                  %{team: "a", n: 1},
                  %{team: "b", withheld: :people},
                  %{team: nil, withheld: :people},
                  %{team: "Other teams", n: 6}
                ], true}
    end

    test "a person in two small teams counts once, and a team without people is small" do
      rows = [%{team: "a"}, %{team: "b"}, %{team: "c"}, %{team: "d"}]
      people = %{"a" => ~w(p1 p2 p3), "b" => ~w(p4 p5), "c" => ~w(p5)}

      assert {_rows, false} = Privacy.breakdown(rows, people, fn _ -> %{} end, nil)
    end
  end

  test "the overview hides a small team and the total that would give it" do
    for p <- ~w(ana ben cai), do: session("big", p, 1.0)
    session("small", "dan", 5.0)

    overview = Analytics.overview(filters())
    assert by_team(overview)["big"].spend == 3.0
    assert by_team(overview)["small"] == %{team: "small", withheld: :people}
    refute Map.has_key?(by_team(overview), "Other teams")
    assert overview.withheld
    assert Privacy.withheld?(filters())

    # The team filter: the large team shows, the small team does not.
    refute Analytics.overview(filters(["big"])).withheld
    assert Analytics.overview(filters(["small"])).withheld
    assert Privacy.withheld?(filters(["small"]))

    # A team without sessions in the window has no people, but its pull
    # requests can still count.
    assert Privacy.withheld?(filters(["ghost"]))

    # A view for one person shows: the role rules decide.
    refute Analytics.overview(filters(:all, "dan@acme.com")).withheld
    refute Privacy.withheld?(filters(["small"], "dan@acme.com"))

    # The cost by team on the usage page follows the same rule.
    assert Analytics.summary(filters()).cost_by_team == [{"big", 3.0}, {"small", :withheld}]

    # A team with few people in this week has no dot on the leverage map.
    assert Map.keys(Analytics.leverage_trail(filters())) == ["big"]
  end

  test "small teams with enough people together show as Other teams, and the total shows" do
    for p <- ~w(ana ben cai), do: session("big", p, 1.0)
    session("small", "dan", 5.0)
    for p <- ~w(eve fay), do: session("tiny", p, 2.0)

    overview = Analytics.overview(filters())
    teams = by_team(overview)

    refute overview.withheld
    assert teams["small"] == %{team: "small", withheld: :people}
    assert teams["tiny"] == %{team: "tiny", withheld: :people}
    assert teams["Other teams"].spend == 9.0
    assert overview.total.spend == 12.0

    assert {"Other teams", 9.0} in Analytics.summary(filters()).cost_by_team
  end

  test "a team with a delivery but no session in the window is small on every page", %{
    conn: conn
  } do
    for p <- ~w(ana ben cai), do: session("big", p, 1.0)
    old = DateTime.add(DateTime.utc_now(), -20 * 86_400)

    "ghost"
    |> session("dan", 1.0, old)
    |> merged_pr(1, DateTime.add(DateTime.utc_now(), -3600), old)

    assert by_team(Analytics.overview(filters()))["ghost"] == %{team: "ghost", withheld: :people}
    assert Privacy.team_people(filters())["ghost"] == []
    assert Privacy.withheld?(filters())

    {:ok, view, _} = live(conn, ~p"/usage")
    assert has_element?(view, "#withheld")

    {:ok, view, _} = live(conn, ~p"/usage?team=big")
    refute has_element?(view, "#withheld")
  end

  test "an agent view shows only when the other agents of its teams are not a small group", %{
    conn: conn
  } do
    for p <- ~w(ana ben cai), do: session("big", p, 1.0)
    codex("big", "dan")

    # All agents minus Claude Code would give the one Codex person.
    refute Privacy.withheld?(filters())
    assert Privacy.withheld?(filters(:all, nil, "codex"))
    assert Privacy.withheld?(filters(:all, nil, "claude_code"))
    assert Privacy.withheld?(filters(["big"], nil, "claude_code"))
    assert Analytics.overview(filters(:all, nil, "claude_code")).withheld

    {:ok, view, _} = live(conn, ~p"/usage?agent=claude_code")
    assert has_element?(view, "#withheld")

    # A team that uses only one agent has no other agents.
    for p <- ~w(eve fay gus), do: session("solo", p, 1.0)
    refute Privacy.withheld?(filters(["solo"], nil, "claude_code"))

    # With enough Codex people, both agent views show.
    for p <- ~w(hal ivy), do: codex("big", p)
    refute Privacy.withheld?(filters(["big"], nil, "claude_code"))
    refute Privacy.withheld?(filters(["big"], nil, "codex"))

    {:ok, view, _} = live(conn, ~p"/usage?agent=claude_code&team=big")
    refute has_element?(view, "#withheld")
  end

  test "the pages and the digest show a notice instead of numbers", %{conn: conn} do
    for p <- ~w(ana ben cai), do: session("big", p, 1.0)
    session("small", "dan", 5.0)

    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#by-team-small", "Fewer than 3 people")
    assert has_element?(view, "#by-team-big", "$3.00")
    assert has_element?(view, "#withheld")
    refute has_element?(view, "#answers")

    {:ok, view, _} = live(conn, ~p"/?team=big")
    assert has_element?(view, "#answers")
    refute has_element?(view, "#withheld")

    for path <- ~w(/usage /context /delivery /outcomes /configs /permissions) do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#withheld", "Fewer than 3 people"), path

      # The notice links to the same page for a larger team.
      view |> element("#withheld-big") |> render_click()
      assert_patch(view, "#{path}?team=big")
      refute has_element?(view, "#withheld"), path
    end

    {:ok, view, _} = live(conn, ~p"/usage?team=big")
    assert has_element?(view, "#cost-by-team", "big")

    assert [%{value: "–", sentence: sentence}] = Notify.digest("small").answers
    assert sentence =~ "Fewer than 3 people"
    assert length(Notify.digest("big").answers) == 3

    now = DateTime.utc_now()
    change = %Geared.Annotations.Annotation{at: DateTime.add(now, -2 * 86_400), team: "small"}

    assert %{status: :withheld, rows: []} =
             Geared.Annotations.Comparison.compare(change, filters(["small"]), 7, now)
  end

  describe "the viewer" do
    setup do: Geared.DataCase.min_group_size(5)

    defp viewer(email, role \\ "admin"),
      do: Geared.AccountsFixtures.user_fixture(%{email: email, role: role})

    test "a person alone sees all numbers of their own install", %{conn: conn} do
      session("solo", "ana", 2.0)
      conn = log_in_user(conn, viewer("ana@acme.com"))

      {:ok, view, _} = live(conn, ~p"/")
      assert has_element?(view, "#answers")
      refute has_element?(view, "#withheld")
      assert has_element?(view, "#by-team-solo", "$2.00")

      for path <- ~w(/usage /context /delivery /outcomes /configs /permissions) do
        {:ok, view, _} = live(conn, path)
        refute has_element?(view, "#withheld"), path
      end

      # Without the viewer, the same group is small.
      assert Privacy.withheld?(filters())
      refute Privacy.withheld?(Map.put(filters(), :viewer, "ana@acme.com"))
    end

    test "two people see the notice, also an admin without sessions", %{conn: conn} do
      session("pair", "ana", 1.0)
      session("pair", "ben", 1.0)

      for user <- [viewer("ana@acme.com", "member"), viewer("cy@acme.com")] do
        Geared.Accounts.add_member(user, Geared.AccountsFixtures.team_fixture("pair"))
        conn = log_in_user(conn, user)

        {:ok, view, _} = live(conn, ~p"/")
        assert has_element?(view, "#withheld"), user.email
        refute has_element?(view, "#answers")
        assert has_element?(view, "#by-team-pair", "Fewer than 5 people")

        {:ok, view, _} = live(conn, ~p"/usage")
        assert has_element?(view, "#withheld"), user.email
      end
    end

    test "the total does not give a small other team", %{conn: conn} do
      session("own", "ana", 1.0)
      session("other", "ben", 4.0)
      conn = log_in_user(conn, viewer("ana@acme.com"))

      {:ok, view, _} = live(conn, ~p"/")
      assert has_element?(view, "#by-team-own", "$1.00")
      assert has_element?(view, "#by-team-other", "Fewer than 5 people")
      assert has_element?(view, "#withheld")

      {:ok, view, _} = live(conn, ~p"/?team=own")
      refute has_element?(view, "#withheld")

      # The viewer and the other person in one team are a group of two.
      session("own", "ben", 4.0)
      {:ok, view, _} = live(conn, ~p"/?team=own")
      assert has_element?(view, "#withheld")
    end
  end
end
