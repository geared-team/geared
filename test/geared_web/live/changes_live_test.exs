defmodule GearedWeb.ChangesLiveTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  import Geared.Fixtures

  test "adds a change, compares it and marks it on the usage charts", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    {:ok, view, _} = live(conn, ~p"/changes")
    assert has_element?(view, "#comparison-empty")

    # The form offers the models of the last 90 days, read once on the first load.
    log("recent", "web", DateTime.add(DateTime.utc_now(), -86_400), "api_request", [
      {"request_id", "r-recent"},
      {"model", "claude-sonnet-5-5"}
    ])

    {:ok, view, _} = live(conn, ~p"/changes")
    # The form opens from its button, so the page starts with the changes.
    refute has_element?(view, "#annotation-form")
    view |> element("#new-change") |> render_click()
    view |> form("#annotation-form", annotation: %{rollout_kind: "model"}) |> render_change()
    assert has_element?(view, "#rollout-values option[value='claude-sonnet-5-5']")

    # One hour after the fixture events (13:05 UTC), so the usage chart has
    # data in the bucket of the change.
    view
    |> form("#annotation-form",
      annotation: %{
        local_at: "2026-11-25T14:05",
        title: "Default model is Opus 5.5",
        rollout_kind: "model",
        rollout_name: "claude-haiku-5-5"
      }
    )
    |> render_submit()

    assert has_element?(view, "#changes", "Default model is Opus 5.5")
    assert has_element?(view, "#comparison", "Default model is Opus 5.5")

    view |> element("#days-7") |> render_click()
    assert has_element?(view, "#days-7[aria-current]")

    {:ok, usage, _} = live(conn, ~p"/spend?range=all")
    assert has_element?(usage, "#chart-cost .marker")

    assert has_element?(
             usage,
             "#chart-cost title",
             "Change: Default model is Opus 5.5 (model: claude-haiku-5-5)"
           )

    assert has_element?(usage, "#markers-note")
  end

  test "the links of the page and the menu keep the page filters of the URL", %{conn: conn} do
    change =
      Geared.Repo.insert!(%Geared.Annotations.Annotation{
        at: DateTime.utc_now(:second),
        title: "New CI runners"
      })

    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&range=7d&agent=codex")
    assert has_element?(view, ~s(#change-#{change.id} a[href*="agent=codex"][href*="range=7d"]))
    assert has_element?(view, ~s(#nav-link-home[href="/?agent=codex&range=7d"]))
  end

  test "a change for all teams uses the weeks before it and says so", %{conn: conn} do
    week = 7 * 86_400
    anchor = Geared.Analytics.TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -3 * week - 7200))
    for w <- -4..2, do: week_of_work("platform", w, if(w < 0, do: 1, else: 3), anchor)

    change =
      Geared.Repo.insert!(%Geared.Annotations.Annotation{at: anchor, title: "New CI runners"})

    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}")
    assert has_element?(view, "#impact-method-own_history", "applies to every team")
    refute has_element?(view, "#impact-method-comparison")
    assert has_element?(view, "#impact-limit")
    assert has_element?(view, "#impact-chart-leverage-before")
    assert has_element?(view, "#impact-chart-leverage-after")

    # The table shows the values and a gray change. The verdict is the one
    # of the weekly effect: $6 every week before and $2 every week after
    # give a band without 0.
    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")
    assert has_element?(view, "#metric-friction", "$6.00")
    assert has_element?(view, "#metric-friction", "$2.00")
    assert has_element?(view, "#metric-friction .bg-muted", "↓ 67%")
    assert has_element?(view, "#weekly-friction", "4.00), better")
    assert has_element?(view, "#status-cost", "better")

    # The change names nothing that it rolls out: no reach gate.
    assert has_element?(view, "#metric-reach", "Reach unknown")
    assert has_element?(view, "#status[data-status=verdict] #reach-unknown")
    assert has_element?(view, "#status-leverage")

    # The dollar rows read the registry: $6 of one person in each week.
    assert has_element?(view, "#metric-spend", "Spend: what all model requests cost")
    assert has_element?(view, "#metric-spend", "$6.00")
    assert has_element?(view, "#metric-spend_per_person", "Spend per active person")
    assert has_element?(view, "#metric-spend_per_person", "$6.00")
  end

  test "the effect waits until half of the active people used the rolled-out skill",
       %{conn: conn} do
    week = 7 * 86_400
    anchor = Geared.Analytics.TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -3 * week - 7200))
    for w <- -4..2, do: week_of_work("platform", w, if(w < 0, do: 1, else: 3), anchor)

    change =
      Geared.Repo.insert!(%Geared.Annotations.Annotation{at: anchor, title: "Review skill"})

    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")
    view |> element("#edit-change") |> render_click()

    view
    |> form("#annotation-form", annotation: %{rollout_kind: "skill"})
    |> render_change()

    view
    |> form("#annotation-form", annotation: %{rollout_kind: "skill", rollout_name: "review"})
    |> render_submit()

    # Nobody ran the skill: the values show, the effect and the verdict wait.
    assert has_element?(view, "#reach-after", "0 of 1 people, 0%")

    assert has_element?(
             view,
             "#status[data-status=reach_below]",
             "Effect waits: 0 of 1 people used the skill review, the effect needs 50%."
           )

    assert has_element?(view, "#metric-friction", "$2.00")
    refute has_element?(view, "#metric-friction", "within noise")
    assert has_element?(view, "#impact-leverage", "The effect waits for reach.")
    refute has_element?(view, "#impact-leverage", "95% band")

    # The person runs the skill one day after the change.
    log("platform-0", "platform", DateTime.add(anchor, 86_400 + 7200), "skill_activated", [
      {"skill.name", "review"}
    ])

    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")
    assert has_element?(view, "#reach-after", "1 of 1 people, 100%")
    assert has_element?(view, "#status[data-status=verdict] #status-leverage")
    refute has_element?(view, "#reach-unknown")
    assert has_element?(view, "#impact-leverage", "95% band")
  end

  # One Claude Code log record of `name` with `extra` attributes.
  defp log(session, team, at, name, extra) do
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr.("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.#{name}"},
                  "attributes" =>
                    [
                      attr.("session.id", session),
                      attr.("user.email", "#{team}@acme.com")
                    ] ++ Enum.map(extra, fn {k, v} -> attr.(k, v) end)
                }
              ]
            }
          ]
        }
      ]
    })
  end

  test "the windows end at the newest event, so steady spend does not fall when the data stops",
       %{conn: conn} do
    # $1 every 6 hours for 30 days, up to 4 days ago.
    newest = DateTime.add(DateTime.utc_now(:second), -4 * 86_400)

    for k <- 0..119 do
      at = DateTime.add(newest, -k * 6 * 3600)

      log("s-#{div(k, 4)}", "web", at, "api_request", [
        {"request_id", "r-#{k}"},
        {"cost_usd", "1"}
      ])
    end

    # The change is between two requests, so each 6-day window has 24.
    change =
      Geared.Repo.insert!(%Geared.Annotations.Annotation{
        at: DateTime.add(newest, -6 * 86_400 + 3 * 3600),
        title: "New CI runners"
      })

    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")

    cells =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#metric-spend td")
      |> Enum.map(&String.trim(LazyHTML.text(&1)))

    assert [_label, "$24.00", "$24.00" | _] = cells
  end

  test "the freshness line follows the team filter", %{conn: conn} do
    for team <- ~w(web api), do: {:ok, _} = Geared.Accounts.create_team(%{name: team})
    now = DateTime.utc_now(:second)
    log("w1", "web", DateTime.add(now, -3600), "api_request", [{"request_id", "r-w1"}])
    log("a1", "api", DateTime.add(now, -6 * 86_400), "api_request", [{"request_id", "r-a1"}])

    {:ok, org, _} = live(conn, ~p"/changes")
    refute has_element?(org, "#no-data-since")

    {:ok, api, _} = live(conn, ~p"/changes?team=api")
    assert has_element?(api, "#no-data-since")
  end

  test "a change for a team that stopped inside the time after it has no verdict",
       %{conn: conn} do
    for team <- ~w(web api), do: {:ok, _} = Geared.Accounts.create_team(%{name: team})
    now = DateTime.utc_now(:second)

    # Both teams work every day for 30 days. api stops 5 days ago.
    for day <- 0..30, {team, last} <- [{"web", 0}, {"api", 5}], day >= last do
      at = DateTime.add(now, -day * 86_400 - 3600)
      log("#{team}-#{day}", team, at, "api_request", [{"request_id", "r-#{team}-#{day}"}])
    end

    for team <- ~w(api web) do
      change =
        Geared.Repo.insert!(%Geared.Annotations.Annotation{
          at: DateTime.add(now, -8 * 86_400),
          title: "New CI runners for #{team}",
          team: team
        })

      {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")
      assert has_element?(view, "[data-status=stopped]") == (team == "api")
    end
  end

  test "a team without comparison teams and with too few weeks shows not enough data",
       %{conn: conn} do
    # The change was 2 weeks and 2 hours ago: 3 weeks before, 2 after.
    week = 7 * 86_400
    anchor = Geared.Analytics.TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -2 * week - 7200))
    for w <- -4..1, do: week_of_work("platform", w, 1, anchor)

    change =
      Geared.Repo.insert!(%Geared.Annotations.Annotation{
        at: anchor,
        title: "Opus 5.5",
        team: "platform"
      })

    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}")
    assert has_element?(view, "#impact-groups", "Comparison: none")

    assert has_element?(
             view,
             "#impact-leverage",
             "Team weeks with the change: 3 before, 2 after, in 3 and 2 calendar weeks."
           )

    refute has_element?(view, "#impact-method-own_history")
    refute has_element?(view, "#impact-limit")
  end

  test "a row has the verdict of its weekly band: within noise when the band crosses 0",
       %{conn: conn} do
    week = 7 * 86_400
    anchor = Geared.Analytics.TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -3 * week - 7200))
    merged = %{-4 => 9, -3 => 5, -2 => 9, -1 => 5, 0 => 9, 1 => 5, 2 => 9}
    for {w, n} <- merged, do: week_of_work("platform", w, n, anchor)

    change =
      Geared.Repo.insert!(%Geared.Annotations.Annotation{at: anchor, title: "New CI runners"})

    # The 7 days before have 5 changes and the 7 days after have 9, but the
    # weeks go up and down on both sides.
    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")
    assert has_element?(view, "#metric-ratio .bg-muted", "↑ 80%")
    refute has_element?(view, "#metric-ratio", "better")
    assert has_element?(view, "#weekly-ratio.bg-muted", "within noise")
    assert has_element?(view, "#status-leverage.bg-muted", "within noise")

    # A row without a weekly band has no verdict.
    refute has_element?(view, "#metric-cost_per_session", "within noise")
    refute has_element?(view, "#weekly-cost_per_session")
  end

  test "without teams, a change for a team compares the whole org and shows no team",
       %{conn: conn} do
    week = 7 * 86_400
    anchor = Geared.Analytics.TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -3 * week - 7200))
    for team <- ["platform", "web"], w <- -2..0, do: week_of_work(team, w, 1, anchor)

    change =
      Geared.Repo.insert!(%Geared.Annotations.Annotation{
        at: anchor,
        title: "Opus 5.5",
        team: "platform"
      })

    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7&team=growth")
    assert has_element?(view, "#teams-off")
    assert has_element?(view, "#change-#{change.id}", "All teams")
    refute has_element?(view, "#change-#{change.id}", "platform")
    refute has_element?(view, "#comparison", "platform")
    assert people_cells(view) == ["2", "2"]

    # An edit without teams keeps the stored team.
    view |> element("#edit-change") |> render_click()

    view
    |> form("#annotation-form", annotation: %{title: "Opus 5.5 for platform"})
    |> render_submit()

    assert %{team: "platform", title: "Opus 5.5 for platform"} =
             Geared.Repo.get!(Geared.Annotations.Annotation, change.id)

    # With teams, the change is for its team again.
    Geared.AccountsFixtures.team_fixture("platform")
    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")
    refute has_element?(view, "#teams-off")
    assert has_element?(view, "#change-#{change.id}", "platform")
    assert people_cells(view) == ["1", "1"]
  end

  describe "a change for one person" do
    setup do
      week = 7 * 86_400

      anchor =
        Geared.Analytics.TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -3 * week - 7200))

      # Two people, one in each team. Each week costs $6 for each person.
      for team <- ["platform", "web"], w <- -4..2, do: week_of_work(team, w, 1, anchor)
      %{anchor: anchor}
    end

    test "compares only the data of that person and has no verdict",
         %{conn: conn, anchor: anchor} do
      {:ok, view, _} = live(conn, ~p"/changes?form=new")
      assert has_element?(view, "#person-values option[value='platform@acme.com']")

      local = anchor |> DateTime.to_naive() |> NaiveDateTime.to_iso8601()

      view
      |> form("#annotation-form",
        annotation: %{local_at: local, title: "Pairing with Ana", person: "platform@acme.com"}
      )
      |> render_submit()

      [change] = Geared.Repo.all(Geared.Annotations.Annotation)
      {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")

      assert has_element?(view, "#change-#{change.id}", "platform@acme.com")
      assert has_element?(view, "#status[data-status=one_person]")
      assert people_cells(view) == ["1", "1"]
      assert has_element?(view, "#metric-spend", "$6.00")
      refute has_element?(view, "#metric-spend", "$12.00")

      # The tooling rows show for one person too, without a verdict.
      assert has_element?(view, "#metric-approvals_per_session", "Approvals by hand per session")
      assert has_element?(view, "#metric-tool_failures")
      assert has_element?(view, "#metric-model-0", "Model mix: Unassigned")
      refute has_element?(view, "#impact")
      refute has_element?(view, "[id^=weekly-]")
      refute has_element?(view, "#metrics", "within noise")

      # The person page counts the change and links to it.
      {:ok, person, _} = live(conn, ~p"/people/platform@acme.com")
      assert has_element?(person, "#person-changes", "1 change for platform")

      assert has_element?(
               person,
               ~s(#person-change-newest[href="/changes?id=#{change.id}"]),
               "Pairing with Ana"
             )

      {:ok, other, _} = live(conn, ~p"/people/web@acme.com")
      refute has_element?(other, "#person-changes")
    end

    test "a member does not see the change for another person", %{anchor: anchor} do
      Geared.Repo.insert!(%Geared.Annotations.Annotation{
        at: anchor,
        title: "Pairing with Ana",
        person: "platform@acme.com"
      })

      org = Geared.Repo.insert!(%Geared.Annotations.Annotation{at: anchor, title: "New CI"})
      member = Geared.AccountsFixtures.user_fixture(email: "web@acme.com", role: "member")
      {:ok, view, _} = live(log_in_user(build_conn(), member), ~p"/changes?form=new")
      # A member cannot add a change, so the form does not open.
      refute has_element?(view, "#new-change")
      refute has_element?(view, "#annotation-form")

      assert has_element?(view, "#change-#{org.id}")
      assert has_element?(view, "#changes li", "New CI")
      refute has_element?(view, "#changes", "Pairing with Ana")
    end
  end

  defp people_cells(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#metric-people td")
    |> Enum.map(&String.trim(LazyHTML.text(&1)))
    |> Enum.slice(1, 2)
  end

  test "shows the errors of a change without a title", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/changes?form=new")

    html =
      view
      |> form("#annotation-form", annotation: %{local_at: "2026-11-01T09:00", title: ""})
      |> render_submit()

    assert html =~ "can&#39;t be blank"
    refute has_element?(view, "#changes li")
  end
end
