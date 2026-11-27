defmodule GearedWeb.DriversLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # The real capture of an interactive Claude Code session for each team
  # and person, two weeks ago.
  defp sessions(people) do
    at = DateTime.to_unix(DateTime.add(DateTime.utc_now(), -14 * 86_400), :nanosecond)

    for {team, email} <- people do
      Geared.Fixtures.otlp("claude_interactive_logs")
      |> update_in(["resourceLogs", Access.all()], fn r ->
        r
        |> update_in(["resource", "attributes"], &[attr("team.name", team) | &1])
        |> update_in(["scopeLogs", Access.all(), "logRecords", Access.all()], fn l ->
          attributes =
            Enum.map(l["attributes"], fn
              %{"key" => "session.id"} -> attr("session.id", "#{team}-#{email}")
              %{"key" => "user.email"} -> attr("user.email", email)
              a -> a
            end)

          %{l | "timeUnixNano" => "#{at}", "attributes" => attributes}
        end)
      end)
      |> then(&Geared.Ingest.ingest("logs", &1))
    end
  end

  test "an admin sees the matrix, the label and the not-enough-data state", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}])
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, view, _} = live(conn, ~p"/drivers")

    assert has_element?(view, "#drivers-matrix")
    assert has_element?(view, "#not-proof", "Correlation, not proof")
    assert has_element?(view, "#not-enough")
    assert has_element?(view, "#cell-claude_md-leverage", "Not collected")
    assert has_element?(view, "header a[href='/drivers']")
  end

  test "a lead sees the page for their teams only", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}, {"api", "bo@acme.com"}])
    conn = log_in_user(conn, user_fixture(role: "lead", teams: ["web"]))
    {:ok, view, _} = live(conn, ~p"/drivers")

    assert has_element?(view, "#drivers", "1 team weeks")
  end

  test "a member cannot open the page and has no link to it", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "member", teams: ["web"]))

    assert {:error, {:redirect, %{to: "/", flash: %{"error" => error}}}} =
             live(conn, ~p"/drivers")

    assert error =~ "admin or a lead"

    {:ok, view, _} = live(conn, ~p"/changes")
    refute has_element?(view, "header a[href='/drivers']")
  end
end
