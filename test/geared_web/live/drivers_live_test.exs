defmodule GearedWeb.DriversLiveTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # The real capture of an interactive Claude Code session for each team
  # and person, two weeks ago, with its own request IDs.
  defp sessions(people) do
    at = DateTime.to_unix(DateTime.add(DateTime.utc_now(), -14 * 86_400), :nanosecond)
    first = "1795661257160000000" |> String.to_integer()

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
              %{"key" => "request_id"} -> attr("request_id", "#{team}-#{l["timeUnixNano"]}")
              a -> a
            end)

          offset = String.to_integer(l["timeUnixNano"]) - first
          %{l | "timeUnixNano" => "#{at + offset}", "attributes" => attributes}
        end)
      end)
      |> then(&Geared.Ingest.ingest("logs", &1))
    end
  end

  test "an admin sees the matrix, the label and the not-enough-data state", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}])
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, view, _} = live(conn, ~p"/drivers")

    # The statistics need team weeks, so the page opens on 90 days.
    assert has_element?(view, "#range-90d[aria-current]")
    assert has_element?(view, "#drivers-matrix")
    assert has_element?(view, "#not-proof", "Correlation, not proof")
    assert has_element?(view, "#not-enough")
    assert has_element?(view, "#cell-claude_md-leverage", "Not collected")
    assert has_element?(view, "#sidebar a[href='/drivers']")
  end

  test "a click on a cell shows the scatter of its team weeks", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}])
    at = DateTime.add(DateTime.utc_now(:second), -14 * 86_400)

    # A merged pull request of a second session of the team gives the week
    # a Leverage.
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", "pr"),
                    attr("user.email", "ana@acme.com"),
                    attr("request_id", "r-pr")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    Geared.Ingest.hook(
      %{
        "session_id" => "pr",
        "tool_use_id" => "t-pr",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/acme/web/pull/1"}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/web/pull/1",
      repo: "acme/web",
      number: 1,
      state: "merged",
      opened_at: at,
      merged_at: DateTime.add(at, 3600),
      closed_at: DateTime.add(at, 3600),
      synced_at: DateTime.utc_now(:second)
    })

    {:ok, view, _} = live(conn, ~p"/drivers")
    assert has_element?(view, "#cell-parallel-leverage", "n = 1, too few")

    view |> element("#cell-parallel-leverage") |> render_click()
    assert has_element?(view, "#drivers-scatter", "Parallel sessions and Leverage")
    assert has_element?(view, "#drivers-points-table li", "web")
  end

  test "a lead without a team sees the team weeks of every team", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}, {"api", "bo@acme.com"}])
    conn = log_in_user(conn, user_fixture(role: "lead"))
    {:ok, view, _} = live(conn, ~p"/drivers")

    assert has_element?(view, "#drivers", "2 team weeks")
  end

  test "the session comparison shows the counts, the gate and a missing signal, inside the team filter",
       %{conn: conn} do
    sessions([{"web", "ana@acme.com"}, {"api", "bo@acme.com"}])
    team_fixture("web")
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, view, _} = live(conn, ~p"/drivers")

    assert has_element?(view, "#sessions-not-proof", "Correlation, not a cause")
    assert has_element?(view, "#work-type-rule", "work type mix")
    # The capture sends no permission mode, so plan mode is not collected.
    assert has_element?(view, "#not-collected-plan")
    render_async(view)
    assert has_element?(view, "#sessions-mode-gap", "missing for 2 of 2 people")
    # No session runs in parallel with another, so the sessions have no
    # match on the other side, and the verdict waits for more sessions.
    assert has_element?(view, "#dropped-parallel", "2 sessions left out")
    assert has_element?(view, "#gate-parallel", "Needs 30 more sessions")
    refute has_element?(view, "[id^='effect-']")

    {:ok, view, _} = live(conn, ~p"/drivers?team=web")
    assert has_element?(view, "#dropped-parallel", "1 session left out")
  end

  test "a member cannot open the page and has no link to it", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "member", teams: ["web"]))

    assert {:error, {:redirect, %{to: "/", flash: %{"error" => error}}}} =
             live(conn, ~p"/drivers")

    assert error =~ "admin or a lead"

    {:ok, view, _} = live(conn, ~p"/changes")
    refute has_element?(view, "#sidebar a[href='/drivers']")
  end
end
