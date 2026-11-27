defmodule GearedWeb.ChangesLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.Fixtures

  test "adds a change, compares it and marks it on the usage charts", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))
    {:ok, view, _} = live(conn, ~p"/changes")
    assert has_element?(view, "#comparison-empty")

    # One hour after the fixture events (13:05 UTC), so the usage chart has
    # data in the bucket of the change.
    view
    |> form("#annotation-form",
      annotation: %{local_at: "2026-11-25T14:05", title: "Default model is Opus 5.5", team: ""}
    )
    |> render_submit()

    assert has_element?(view, "#changes", "Default model is Opus 5.5")
    assert has_element?(view, "#comparison", "Default model is Opus 5.5")

    view |> element("#days-7") |> render_click()
    assert has_element?(view, "#days-7[aria-current]")

    {:ok, usage, _} = live(conn, ~p"/usage?range=all")
    assert has_element?(usage, "#chart-cost .marker")
    assert has_element?(usage, "#chart-cost title", "Change: Default model is Opus 5.5")
    assert has_element?(usage, "#markers-note")
  end

  test "a change for all teams says that it has no comparison group", %{conn: conn} do
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    Geared.Repo.insert!(%Geared.Annotations.Annotation{
      at: DateTime.add(DateTime.utc_now(:second), -86_400),
      title: "New CI runners"
    })

    {:ok, view, _} = live(conn, ~p"/changes")
    assert has_element?(view, "#impact-none", "no team without it")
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
