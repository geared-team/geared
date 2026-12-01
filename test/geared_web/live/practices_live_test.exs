defmodule GearedWeb.PracticesLiveTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.Analytics.Configs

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

  # A Stop hook now, so the data reaches now and a preset window ends now
  # (`GearedWeb.DateRange`).
  defp fresh_data do
    Geared.Ingest.hook(
      %{"session_id" => "fresh", "hook_event_name" => "Stop"},
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.utc_now())}"
      }
    )
  end

  defp admin(conn), do: log_in_user(conn, user_fixture(role: "admin"))

  test "an admin sees the answer, the freshness line and the not-enough-data states", %{
    conn: conn
  } do
    sessions([{"web", "ana@acme.com"}])
    {:ok, view, _} = live(admin(conn), ~p"/practices")

    # The weeks need a long window, so the page opens on 90 days.
    assert has_element?(view, "#range-90d[aria-current]")

    assert has_element?(
             view,
             "#answer-text",
             "No practice, skill or configuration group has enough"
           )

    assert has_element?(view, "#how-sure", "30 sessions and 10 delivered changes on each side")
    assert has_element?(view, "#freshness")
    assert has_element?(view, "#not-proof", "Correlation, not proof")
    assert has_element?(view, "#not-enough")
    assert has_element?(view, "#sidebar a[href='/practices']")
    refute has_element?(view, "#findings")
  end

  test "the weeks are of the org without teams, and of each team with teams", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}, {"api", "bo@acme.com"}])
    fresh_data()
    conn = log_in_user(conn, user_fixture(role: "lead"))

    {:ok, view, _} = live(conn, ~p"/practices")
    assert has_element?(view, "#weeks-count", "1 week in this range")

    team_fixture("web")
    {:ok, view, _} = live(conn, ~p"/practices")
    assert has_element?(view, "#weeks-count", "2 team weeks in this range")
  end

  test "the session comparison shows the counts, the gate and a missing signal, inside the team filter",
       %{conn: conn} do
    sessions([{"web", "ana@acme.com"}, {"api", "bo@acme.com"}])
    team_fixture("web")
    conn = admin(conn)
    {:ok, view, _} = live(conn, ~p"/practices")

    assert has_element?(view, "#sessions-not-proof", "Correlation, not a cause")
    assert has_element?(view, "#work-type-rule", "work type mix")
    # The capture sends no permission mode, so plan mode is not collected.
    assert has_element?(view, "#not-collected-plan")
    assert has_element?(view, "#difference-plan", "Not collected")
    render_async(view)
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
                    attr("tool_parameters", Jason.encode!(%{"skill_name" => skill}))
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
             "Sessions with subagents cost more per change: $114.00 against $45.00. " <>
               "The difference is clear, from 12 changes with it and 60 changes without it."

    refute answer =~ "interval"
    assert [interval, _rule] = GearedWeb.PracticesLive.how_sure([row])
    assert interval =~ "95% interval"

    lower = %{row | effects: %{cost_per_change: %{difference: -0.5, low: -0.8, high: -0.2}}}
    assert GearedWeb.PracticesLive.answer([lower]) =~ "cost less per change"

    noise = %{row | effects: %{cost_per_change: %{difference: 0.1, low: -0.2, high: 0.4}}}

    assert GearedWeb.PracticesLive.answer([noise]) ==
             "No practice, skill or configuration group makes a clear difference yet. 1 of 1 has enough sessions."
  end

  test "a member cannot open the page or export its rows, and has no link to it", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "member", teams: ["web"]))

    assert {:error, {:redirect, %{to: "/", flash: %{"error" => error}}}} =
             live(conn, ~p"/practices")

    assert error =~ "admin or a lead"
    assert get(conn, ~p"/export/practices").status == 403
    assert get(conn, ~p"/export/configs").status == 403

    {:ok, view, _} = live(conn, ~p"/changes")
    refute has_element?(view, "#sidebar a[href='/practices']")
  end

  test "a lead exports the comparisons and the configurations", %{conn: conn} do
    sessions([{"web", "ana@acme.com"}])
    start("s1", "0123456789abcdef", 10)
    conn = log_in_user(conn, user_fixture(role: "lead"))

    practices = get(conn, ~p"/export/practices")
    assert practices.status == 200
    assert [header, plan | _] = String.split(practices.resp_body, "\r\n")
    assert header =~ "Comparison,Kind,Sessions with"
    assert plan =~ "Plan mode,practice,0,0,0,0,false"

    configs = get(conn, ~p"/export/configs")
    assert configs.status == 200
    assert configs.resp_body =~ "CLAUDE.md,"
  end

  test "the drivers and configurations pages redirect to the practices page with their query",
       %{conn: conn} do
    conn = admin(conn)

    assert redirected_to(get(conn, "/drivers?range=7d&team=web")) ==
             "/practices?range=7d&team=web"

    assert redirected_to(get(conn, "/configs?from=2026-11-01&to=2026-11-20")) ==
             "/practices?from=2026-11-01&to=2026-11-20"

    assert redirected_to(get(conn, "/configs")) == "/practices"
  end

  describe "configurations" do
    test "the list has the configurations of the selected range, 90 days by default", %{
      conn: conn
    } do
      start("s1", "0123456789abcdef", 10)
      fresh_data()

      {:ok, view, _} = live(conn, ~p"/practices")
      assert has_element?(view, "#configs-table td", "CLAUDE.md")

      {:ok, view, _} = live(conn, ~p"/practices?range=7d")
      refute has_element?(view, "#configs-table td", "CLAUDE.md")
    end

    test "each configuration shows what it holds and what changed from the one before", %{
      conn: conn
    } do
      config = fn days, hash, servers ->
        Geared.Ingest.hook(
          %{
            "session_id" => "c#{days}",
            "hook_event_name" => "SessionStart",
            "user_email" => "ana@acme.dev",
            "geared_config" => %{
              "CLAUDE.md" => hash,
              "skills" => [%{"name" => "review", "scope" => "project"}],
              "mcp_servers" => Enum.map(servers, &%{"name" => &1, "scope" => "user"}),
              "plugins" => [],
              "rules" => %{"allow" => 4, "deny" => 1}
            }
          },
          %{
            "x-geared-agent" => "claude_code",
            "x-geared-repo" => "github.com/acme/api",
            "x-geared-time" =>
              "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -days * 86_400))}"
          }
        )
      end

      config.(3, "aaaaaaaaaaaaaaaa", ["github"])
      config.(1, "bbbbbbbbbbbbbbbb", ["github", "sentry"])
      fresh_data()

      {:ok, view, _} = live(conn, ~p"/practices")
      # The newest configuration comes first.
      [new, old] = doc_ids(view, "#configs-table tbody tr")

      assert has_element?(view, "#config-#{new}-contents", "MCP servers: github, sentry")
      assert has_element?(view, "#config-#{new}-contents", "Skills: review")
      assert has_element?(view, "#config-#{new}-contents", "Rules: 4 allow, 1 deny")

      assert has_element?(
               view,
               "#config-#{new}-change",
               "ana@acme.dev: CLAUDE.md changed, MCP server sentry added"
             )

      assert has_element?(view, "#config-#{old}-change", "No earlier configuration")
    end

    test "an empty list names the missing configuration and links the health page", %{
      conn: conn
    } do
      sessions([{"web", "nora@example.com"}])

      {:ok, view, _} = live(conn, ~p"/practices")
      render_async(view)
      assert has_element?(view, "#configs-gap", "Configuration: missing for 1 of 1 people.")
      assert has_element?(view, ~s(#configs-gap a[href="/data-health"]))
    end

    test "an admin names selected configurations, and the group joins the comparisons" do
      start("g1", "aaaaaaaaaaaaaaaa", 1)
      start("g2", "bbbbbbbbbbbbbbbb", 1)
      conn = admin(build_conn())
      {:ok, view, _} = live(conn, ~p"/practices")
      [fp_a, fp_b] = view |> doc_ids("#configs-table tbody tr") |> Enum.sort()

      view |> element("#select-#{fp_a}") |> render_click()
      view |> element("#select-#{fp_b}") |> render_click()
      view |> form("#group-form", group: %{name: "with the security MCP"}) |> render_submit()

      [group] = Configs.list_groups()
      assert has_element?(view, "#group-names", "with the security MCP")
      assert has_element?(view, "#practice-group-#{group.id}", "with the security MCP")
      assert has_element?(view, "#difference-group-#{group.id}")

      {:ok, sessions, _} = live(conn, ~p"/sessions?config_group=with the security MCP")
      assert has_element?(sessions, "#session-g1")
      assert has_element?(sessions, "#session-g2")

      # A second group with the same name fails.
      view |> element("#select-#{fp_a}") |> render_click()
      view |> form("#group-form", group: %{name: "with the security MCP"}) |> render_submit()
      assert has_element?(view, "#group-form", "a group has this name")

      view |> element("#delete-group-#{group.id}") |> render_click()
      assert Configs.list_groups() == []
    end

    test "a lead sees the groups, and the page refuses to save a group for a lead" do
      start("g1", "aaaaaaaaaaaaaaaa", 1)
      until = DateTime.utc_now()
      filters = %{since: DateTime.add(until, -30 * 86_400), until: until, teams: :all}
      [%{fingerprint: fp}] = Configs.configs(filters)
      {:ok, _} = Configs.create_group(%{name: "baseline", fingerprints: [fp]})

      lead = user_fixture(role: "lead", teams: ["design"])
      {:ok, view, _} = live(log_in_user(build_conn(), lead), ~p"/practices")

      assert has_element?(view, "#group-names", "baseline")
      refute has_element?(view, "#group-form")
      refute has_element?(view, "[id^='delete-group-']")

      render_hook(view, "save_group", %{"group" => %{"name" => "forged"}})
      assert Enum.map(Configs.list_groups(), & &1.name) == ["baseline"]
    end
  end

  # The fingerprints of the configuration rows, from their DOM IDs.
  defp doc_ids(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> Enum.map(fn row ->
      row |> LazyHTML.attribute("id") |> hd() |> String.trim_leading("config-")
    end)
  end
end
