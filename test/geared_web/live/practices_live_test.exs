defmodule GearedWeb.PracticesLiveTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # The synthetic fixture for an interactive Claude Code session for each team
  # and person, two weeks ago, with its own request IDs.
  defp sessions(people) do
    at = DateTime.to_unix(DateTime.add(DateTime.utc_now(), -14 * 86_400), :nanosecond)
    logs = Geared.Fixtures.otlp("claude_interactive_logs")

    first = logs |> Geared.Ingest.Otlp.events() |> Enum.min_by(& &1.time, DateTime)
    start = DateTime.to_unix(first.time, :nanosecond)

    for {team, email} <- people do
      logs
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

          offset = String.to_integer(l["timeUnixNano"]) - start
          %{l | "timeUnixNano" => "#{at + offset}", "attributes" => attributes}
        end)
      end)
      |> then(&Geared.Ingest.ingest("logs", &1))
    end
  end

  # A SessionStart hook with the configuration `hash`, `days` ago.
  defp start(id, hash, days) do
    at = DateTime.add(DateTime.utc_now(), -days * 86_400)

    Geared.Ingest.hook(
      %{
        "session_id" => id,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{"CLAUDE.md" => hash}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-team" => "design",
        "x-geared-time" => "#{DateTime.to_unix(at)}"
      }
    )
  end

  defp admin(conn), do: log_in_user(conn, user_fixture(role: "admin"))

  test "an admin sees the answer, the freshness line and the not-enough-data states", %{
    conn: conn
  } do
    sessions([{"web", "ana@acme.com"}])
    {:ok, view, _} = live(admin(conn), ~p"/practices")

    # The comparisons need many sessions, so the page opens on 90 days.
    assert has_element?(view, "#range-90d[aria-current]")

    assert has_element?(
             view,
             "#answer-text",
             "Too few sessions to compare practices"
           )

    assert has_element?(view, "#how-sure", "Each group needs 30 sessions and 10 merged PRs")
    assert has_element?(view, "#freshness")
    assert has_element?(view, "#sidebar a[href='/practices']")
    refute has_element?(view, "#findings")
  end

  test "the session comparison shows the counts, the gate and a missing signal, inside the team filter",
       %{conn: conn} do
    sessions([{"web", "ana@acme.com"}, {"api", "bo@acme.com"}])
    team_fixture("web")
    conn = admin(conn)
    {:ok, view, _} = live(conn, ~p"/practices")

    assert has_element?(view, "#sessions-not-proof", "This comparison cannot show cause.")
    assert has_element?(view, "#work-type-rule", "work type mix")
    assert has_element?(view, "#practice-mcp", "An MCP server")
    # The capture sends no permission mode, so plan mode is not collected.
    assert has_element?(view, "#not-collected-plan")
    assert has_element?(view, "#difference-plan", "Not collected")
    render_async(view, 5_000)
    assert has_element?(view, "#sessions-mode-gap", "missing for 2 of 2 people")
    # No session runs in parallel with another, so the sessions have no
    # match on the other side, and the verdict waits for more sessions.
    assert has_element?(view, "#dropped-parallel", "2 sessions left out")
    assert has_element?(view, "#gate-parallel", "Needs 30 more sessions")
    assert has_element?(view, "#difference-parallel", "Needs 30 more sessions")
    refute has_element?(view, "[id^='effect-']")

    {:ok, view, _} = live(conn, ~p"/practices?team=web")
    assert has_element?(view, "#dropped-parallel", "1 session left out")
  end

  # A Skill tool call of `skill` in the session of `sessions/1` for `email`.
  defp skill_run(team, email, skill) do
    at = DateTime.add(DateTime.utc_now(), -14 * 86_400 + 60)

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.tool_result"},
                  "attributes" => [
                    attr("session.id", "#{team}-#{email}"),
                    attr("user.email", email),
                    attr("tool_use_id", "skill-#{email}"),
                    attr("tool_name", "Skill"),
                    attr("success", "true"),
                    attr("tool_parameters", JSON.encode!(%{"skill_name" => skill}))
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  test "each skill that sessions ran is one more comparison with the same gate", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}, {"api", "bo@acme.com"}])
    skill_run("web", "ana@acme.com", "review")
    conn = admin(conn)

    {:ok, view, _} = live(conn, ~p"/practices")
    assert has_element?(view, "#practice-skill-review", "Sessions that ran this skill")
    assert has_element?(view, "#gate-skill-review", "Needs")

    assert has_element?(
             view,
             "#sessions-skill-review[href*='/sessions?'][href*='skill=review']"
           )

    assert has_element?(view, "#waiting-skills", "1 skill without enough data")
    assert has_element?(view, "#difference-skill-review", "review: Needs")

    assert get(conn, ~p"/export/practices").resp_body =~ "review,skill,"
  end

  test "the answer says the clearest difference in plain words, and the interval goes behind a detail" do
    side = fn sessions, deliveries, cost ->
      %{sessions: sessions, deliveries: deliveries, values: %{cost_per_change: cost}}
    end

    row = %{
      key: :subagents,
      label: "Subagents",
      kind: :practice,
      gate: :ok,
      with: side.(40, 12, 114.0),
      without: side.(200, 60, 45.0),
      effects: %{cost_per_change: %{difference: 1.53, low: 0.54, high: 2.52}}
    }

    answer = GearedWeb.PracticesLive.answer([row])

    assert answer ==
             "Sessions with subagents have a higher token cost per merge: $114.00 against $45.00."

    refute answer =~ "interval"
    assert [base, interval, _rule] = GearedWeb.PracticesLive.how_sure([row])
    assert base =~ "12 merged PRs in the first group and 60 merged PRs"
    assert interval =~ "95% interval"

    lower = %{row | effects: %{cost_per_change: %{difference: -0.5, low: -0.8, high: -0.2}}}
    assert GearedWeb.PracticesLive.answer([lower]) =~ "have a lower token cost per merge"

    noise = %{row | effects: %{cost_per_change: %{difference: 0.1, low: -0.2, high: 0.4}}}

    assert GearedWeb.PracticesLive.answer([noise]) ==
             "No clear difference yet. 1 of 1 has enough sessions."
  end

  test "parallel sessions keep the sample sizes and the interval in the evidence" do
    row = %{
      key: :parallel,
      with: %{deliveries: 30, values: %{human_time_per_delivery: 7.2}},
      without: %{deliveries: 19, values: %{human_time_per_delivery: 12.2}},
      effects: %{human_time_per_delivery: %{difference: -0.41, low: -0.71, high: -0.11}}
    }

    assert GearedWeb.PracticesLive.answer([row]) ==
             "Parallel sessions averaged 7.2 h of human time per merged PR. Other sessions averaged 12.2 h."

    assert [base, interval, _] = GearedWeb.PracticesLive.how_sure([row])
    assert base =~ "30 merged PRs in the first group and 19 merged PRs"
    assert interval =~ "−71% to −11%"
  end

  test "a member cannot open the page or export its rows, and has no link to it", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "member", teams: ["web"]))

    assert {:error, {:redirect, %{to: "/", flash: %{"error" => error}}}} =
             live(conn, ~p"/practices")

    assert error =~ "admin or a lead"
    assert get(conn, ~p"/export/practices").status == 403
    assert get(conn, ~p"/export/configs").status == 404

    {:ok, view, _} = live(conn, ~p"/changes")
    refute has_element?(view, "#sidebar a[href='/practices']")
  end

  test "a lead exports the comparisons", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}])
    start("s1", "0123456789abcdef", 10)
    conn = log_in_user(conn, user_fixture(role: "lead"))

    practices = get(conn, ~p"/export/practices")
    assert practices.status == 200
    assert [header, plan | _] = String.split(practices.resp_body, "\r\n")
    assert header =~ "Comparison,Kind,Sessions with"
    assert plan =~ "Plan mode,practice,0,0,0,0,false"
  end

  test "the drivers and configurations pages redirect to the practices page with their query",
       %{conn: conn} do
    conn = admin(conn)

    assert redirected_to(get(conn, "/drivers?range=7d&team=web")) ==
             "/practices?range=7d&team=web"

    assert redirected_to(get(conn, "/configs?from=2026-11-01&to=2026-11-20")) ==
             "/practices?from=2026-11-01&to=2026-11-20"

    assert redirected_to(get(conn, "/configs")) == "/practices"

    assert redirected_to(get(conn, "/practices/configurations?range=7d")) ==
             "/practices?range=7d"
  end
end
