defmodule GearedWeb.PeopleLiveTest do
  use GearedWeb.ConnCase, async: true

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
    {:ok, view, _} = live(conn, ~p"/people")

    assert has_element?(view, "#seats-claude_code", "3")
    assert has_element?(view, "#supervision-table", "probe")
    assert has_element?(view, "#supervision-table a", "redacted-user.email")

    # One person is too few for the habit of a team, and a session without a team has no roster.
    assert has_element?(view, "#habit-none", "Fewer than 5 people")
    assert has_element?(view, "#habit-none", "No roster")
  end

  test "the person page shows the period and each of the last 8 weeks", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/people/redacted-user.email")

    assert has_element?(view, "#supervision-table", "Last 14 days")

    assert view
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#supervision-table tbody tr")
           |> Enum.count() == 9

    assert has_element?(view, "#modes-sessions")
  end
end
