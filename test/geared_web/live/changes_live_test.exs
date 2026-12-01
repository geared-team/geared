defmodule GearedWeb.ChangesLiveTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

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

    # 1 delivery before and 3 after are below the minimum of 5: the table
    # shows the values and a gray change.
    {:ok, view, _} = live(conn, ~p"/changes?id=#{change.id}&days=7")
    assert has_element?(view, "#metric-friction", "$6.00")
    assert has_element?(view, "#metric-friction", "$2.00")
    assert has_element?(view, "#metric-friction .bg-muted", "↓ 67%, within noise")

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

  test "shows the errors of a change without a title", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/changes")

    html =
      view
      |> form("#annotation-form", annotation: %{local_at: "2026-11-01T09:00", title: ""})
      |> render_submit()

    assert html =~ "can&#39;t be blank"
    refute has_element?(view, "#changes li")
  end
end
