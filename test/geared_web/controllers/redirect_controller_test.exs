defmodule GearedWeb.RedirectControllerTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "an old page path opens the new page with the same query", %{conn: conn} do
    assert redirected_to(get(conn, "/usage?range=7d&team=web")) == "/spend?range=7d&team=web"
    assert redirected_to(get(conn, "/usage")) == "/spend"

    assert redirected_to(get(conn, "/people?from=2026-11-01&to=2026-11-07&sort=spend")) ==
             "/adoption?from=2026-11-01&to=2026-11-07&sort=spend"

    assert redirected_to(get(conn, "/health?range=7d&person=ana%40acme.dev")) ==
             "/data-health?range=7d&person=ana%40acme.dev"
  end

  test "a person page keeps its path", %{conn: conn} do
    assert {:ok, _view, _html} = live(conn, ~p"/people/ana@acme.dev")
  end
end
