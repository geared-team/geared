defmodule GearedWeb.PeopleLiveTest do
  # The page reads the minimum of turns, a global setting that other tests change.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup do
    # The synthetic fixtures of an interactive Claude Code session and of claude -p.
    for name <- ~w(claude_interactive_logs claude_logs) do
      body =
        Geared.Fixtures.otlp(name)
        |> put_in(
          [
            Access.key!("resourceLogs"),
            Access.all(),
            "scopeLogs",
            Access.all(),
            "logRecords",
            Access.all(),
            "timeUnixNano"
          ],
          "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600), :nanosecond)}"
        )

      Geared.Ingest.ingest("logs", body)
    end

    :ok
  end

  test "the supervision load of each person and team shows on the attention page", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/attention")
    assert has_element?(view, "#supervision-table a", "redacted-user.email")
    refute has_element?(view, "#supervision-table", "probe")

    Geared.AccountsFixtures.team_fixture("probe")

    {:ok, view, _} = live(conn, ~p"/attention")
    assert has_element?(view, "#supervision-table", "probe")

    {:ok, adoption, _} = live(conn, ~p"/adoption")
    # A session without a team has no roster.
    assert has_element?(adoption, "#habit-none", "No roster")
  end

  test "the adoption page shows the busiest hour of the week", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#busy-week-headline", "The busiest hour is")
    assert has_element?(view, "#chart-busy-week-table tbody tr", "Sunday")
  end

  test "one person shows their numbers, with one row for everyone without teams", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#answer-text", "1 person used the agents in the last 30 days.")
    assert has_element?(view, "#chart-weekly")
    refute has_element?(view, "#teams-timeline")
    assert has_element?(view, "#habit-none")
    refute has_element?(view, "#habit-none", "Fewer than")
    assert has_element?(view, "#person-numbers-table a", "redacted-user.email")
    refute has_element?(view, "#person-map")

    Geared.AccountsFixtures.team_fixture("probe")

    {:ok, view, _} = live(conn, ~p"/adoption")
    # Each row ends with the people of its sessions and their sessions per person.
    assert has_element?(view, "#teams-chart text", "1 person, 1.0 per person")
    refute has_element?(view, "#teams-chart text", "2.0 per person")
    # The claude -p session is of team probe and links to its sessions. The
    # interactive session has no team, so its row has no link.
    assert has_element?(view, ~s(#teams-chart a[href*="team=probe"]), "probe")
    assert has_element?(view, "#teams-chart text", "No team")
    refute has_element?(view, ~s(#teams-chart a), "No team")
  end

  test "the human time of a person shows as a small bar in the person table", %{conn: conn} do
    at = DateTime.add(DateTime.utc_now(), -3600)

    for {event, offset, extra} <- [
          {"UserPromptSubmit", 0,
           %{
             "prompt_id" => "b-1",
             "prompt_origin" => "human",
             "own_length" => "20-99",
             "paste_ratio" => "none",
             "ack" => "none"
           }},
          {"Stop", 600, %{}}
        ] do
      Geared.Ingest.hook(
        Map.merge(
          %{"session_id" => "b", "hook_event_name" => event, "user_email" => "bo@acme.dev"},
          extra
        ),
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(at) + offset}"
        }
      )
    end

    {:ok, view, _} = live(conn, ~p"/adoption")
    # Bo has the most human time, so the bar is full. The other person has none.
    assert has_element?(view, ~s(tr[id="person-numbers-bo@acme.dev"] [style="width: 100.0%"]))

    assert has_element?(
             view,
             ~s(tr[id="person-numbers-redacted-user.email"] [style="width: 0.0%"])
           )
  end

  test "a past range moves the cards of a fixed length to the end of the range", %{conn: conn} do
    to = Date.add(Date.utc_today(), -8)
    range = %{from: Date.to_iso8601(Date.add(to, -6)), to: Date.to_iso8601(to)}

    {:ok, view, _} = live(conn, ~p"/adoption?#{range}")
    assert has_element?(view, "#habit", "4 weeks to #{Calendar.strftime(to, "%b %-d")}")
    assert has_element?(view, "#answer-text", "0 people used the agents")
    assert has_element?(view, ~s(#range-7d[href="/adoption?range=7d"]))

    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#habit", "last 4 weeks")
    assert has_element?(view, "#habit-line", "days on which each person worked")
    assert has_element?(view, "#habit-how summary", "How are stages counted?")
    assert has_element?(view, "#habit-how", "An active day has a human prompt")

    # A person link opens the same window, so the person page shows the same numbers.
    assert has_element?(view, ~s(#person-numbers-table a[href*="range=30d"]))
    {:ok, attention, _} = live(conn, ~p"/attention")
    assert has_element?(attention, ~s(#supervision-table a[href*="range=30d"]))
  end

  test "the person page says that everyone can see it without accounts", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/people/redacted-user.email")

    assert has_element?(
             view,
             "#who-can-see",
             "Everyone with access to this server can see this page."
           )
  end

  test "home and a view without a viewer show a team of one person", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#answers")

    now = DateTime.utc_now()
    f = %{since: DateTime.add(now, -7 * 86_400), until: now, teams: :all, person: nil, agent: nil}
    assert %{active: 1, weekly: [_ | _]} = Geared.Analytics.people(f)
  end
end
