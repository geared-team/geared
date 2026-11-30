defmodule GearedWeb.PeopleLiveTest do
  # The page reads the minimum of turns, a global setting that other tests change.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup do
    {:ok, _} = Geared.Seats.save(%{"claude_code" => "3"})

    # The real captures of an interactive Claude Code session and of claude -p.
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

  test "the people page shows seats and the supervision load of each person and team", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#seats-claude_code", "3")
    assert has_element?(view, "#supervision-table a", "redacted-user.email")
    refute has_element?(view, "#supervision-table", "probe")

    Geared.AccountsFixtures.team_fixture("probe")
    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#supervision-table", "probe")

    # A session without a team has no roster.
    assert has_element?(view, "#habit-none", "No roster")
  end

  test "one person shows their numbers, with one row for everyone without teams", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/adoption")

    assert has_element?(view, "#stat-active", "1")
    assert has_element?(view, "#chart-weekly")
    refute has_element?(view, "#by-team")
    assert has_element?(view, "#habit-none")
    refute has_element?(view, "#habit-none", "Fewer than")

    # Fewer turns than the minimum show the mix with the low confidence label.
    assert has_element?(view, "#turn-classes-none [style*=width]")
    assert has_element?(view, "#turn-classes-none-low-confidence", "Low confidence")

    Geared.AccountsFixtures.team_fixture("probe")
    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#by-team-probe", "1")
  end

  test "a past range moves the cards of a fixed length to the end of the range", %{conn: conn} do
    to = Date.add(Date.utc_today(), -8)
    range = %{from: Date.to_iso8601(Date.add(to, -6)), to: Date.to_iso8601(to)}

    {:ok, view, _} = live(conn, ~p"/adoption?#{range}")

    assert has_element?(
             view,
             "#loom",
             "Session loom: 7 days to #{Calendar.strftime(to, "%b %-d")}"
           )

    refute has_element?(view, "#session-loom title")
    refute has_element?(view, "#supervision-table", "probe")
    assert has_element?(view, ~s(#range-7d[href="/adoption?range=7d"]))

    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#loom", "Session loom: last 7 days")
    assert has_element?(view, "#session-loom title", "Claude Code")
    # A person link opens the same window, so the person page shows the same numbers.
    assert has_element?(view, ~s(#supervision-table a[href*="range=30d"]))
  end

  test "the parallel sessions chart is in the team view", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/adoption?view=team")
    assert has_element?(view, "#parallel")
    # The only session has no delivery, so no team week has a Leverage.
    assert has_element?(view, "#parallel-not-enough", "this view has 0")

    {:ok, view, _} = live(conn, ~p"/adoption")
    refute has_element?(view, "#parallel")
  end

  test "the turn classes of a team with 50 turns show as shares", %{conn: conn} do
    at = DateTime.add(DateTime.utc_now(), -3600)

    for p <- 1..5, i <- 1..10 do
      Geared.Ingest.hook(
        %{
          "session_id" => "big-#{p}",
          "hook_event_name" => "UserPromptSubmit",
          "prompt_id" => "big-#{p}-#{i}",
          "prompt_origin" => "human",
          "user_email" => "p#{p}@acme.dev",
          "own_length" => if(i == 1, do: "1-19", else: "20-99"),
          "paste_ratio" => "none",
          "ack" => "none"
        },
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(DateTime.add(at, i * 60))}",
          "x-geared-team" => "big"
        }
      )
    end

    Geared.AccountsFixtures.team_fixture("big")
    {:ok, view, _} = live(conn, ~p"/adoption")

    # The first turn of each person says too little, so 5 of 50 turns are
    # unclassified.
    assert has_element?(view, "#turn-classes-big", "90.0%")
    assert has_element?(view, "#turn-classes-big", "10.0%")
    assert has_element?(view, "#turn-classes-big", "50")
  end

  test "the person page shows the period and each of the last 8 weeks", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/people/redacted-user.email")

    assert has_element?(view, "#supervision-table", "Last 30 days")

    assert has_element?(
             view,
             "#who-can-see",
             "Everyone with access to this server can see this page."
           )

    assert view
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#supervision-table tbody tr")
           |> Enum.count() == 9

    assert has_element?(view, "#modes-sessions")
  end

  test "home and a view without a viewer show a team of one person", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#answers")

    now = DateTime.utc_now()
    f = %{since: DateTime.add(now, -7 * 86_400), until: now, teams: :all, person: nil, agent: nil}
    assert %{active: 1, weekly: [_ | _]} = Geared.Analytics.people(f)
  end
end
