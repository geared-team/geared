defmodule GearedWeb.LayoutsTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  import Geared.Fixtures

  @groups %{
    "outcomes" => ~w(delivery outcomes changes),
    "people" => ~w(adoption sessions attention skills),
    "cost" => ~w(spend context),
    "tooling" => ~w(permissions configs mcp health drivers),
    "workspace" => ~w(setup settings admin)
  }

  defp admin(conn), do: log_in_user(conn, user_fixture(role: "admin"))

  test "an admin sees every branch with its pages, and the branch of the page is open", %{
    conn: conn
  } do
    {:ok, view, _} = live(admin(conn), ~p"/spend")

    for {group, pages} <- @groups,
        page <- pages,
        do: assert(has_element?(view, "#nav-#{group}-pages #nav-link-#{page}"))

    assert has_element?(
             view,
             "#nav-cost-toggle[aria-current=true][aria-expanded=true][aria-controls=nav-cost-pages]"
           )

    refute has_element?(view, "#nav-outcomes-toggle[aria-current]")

    # Only the other branches can close.
    assert has_element?(view, "#nav-cost[data-current]")
    refute has_element?(view, "#nav-outcomes[data-current]")
    assert has_element?(view, "#nav-closed-rules", ~s([id="nav-outcomes"]))
    refute has_element?(view, "#nav-closed-rules", ~s([id="nav-cost"]))

    assert has_element?(view, "#nav-cost-pages #nav-link-spend[aria-current=page]")
    refute has_element?(view, "#nav-link-context[aria-current]")
    refute has_element?(view, "#nav-drill")
    assert has_element?(view, "#nav-menu-button[aria-controls=sidebar]")
    assert has_element?(view, "#page #range-row")

    for id <- ~w(current-user log-out theme-toggle),
        do: assert(has_element?(view, "#sidebar ##{id}"))
  end

  test "a visitor who is not logged in sees no sidebar", %{conn: conn} do
    # With a person, Geared no longer runs open (`Geared.Accounts.Scope.open/0`).
    user_fixture()
    {:ok, view, _} = live(conn, ~p"/users/log-in")

    refute has_element?(view, "#sidebar")
    refute has_element?(view, "#nav-menu-button")
  end

  test "a lead sees the drivers page but not the admin pages", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "lead")), ~p"/drivers")

    assert has_element?(view, "#nav-tooling-toggle[aria-current=true]")
    assert has_element?(view, "#nav-tooling-pages #nav-link-drivers[aria-current=page]")
    assert has_element?(view, "#nav-workspace-pages #nav-link-setup")
    refute has_element?(view, "#nav-link-settings")
    refute has_element?(view, "#nav-link-admin")
  end

  test "a member does not see the lead and admin pages", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture()), ~p"/changes")

    # The changes page has no range, so it names its path.
    assert has_element?(view, "#nav-outcomes-toggle[aria-current=true]")
    assert has_element?(view, "#nav-outcomes-pages #nav-link-changes[aria-current=page]")
    assert has_element?(view, "#nav-tooling-pages #nav-link-permissions")
    refute has_element?(view, "#nav-link-drivers")
    refute has_element?(view, "#nav-link-admin")
    refute has_element?(view, "#nav-link-settings")
    refute has_element?(view, "#range-row")

    # The workspace branch of a member has one page.
    assert has_element?(view, "#nav-workspace-toggle[aria-controls=nav-workspace-pages]")
    assert has_element?(view, "#nav-workspace-pages #nav-link-setup")
  end

  test "a drill page shows as a child of the page above it", %{conn: conn} do
    conn = admin(conn)
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    for {path, group, parent, label} <- [
          {~p"/people/#{"ana@acme.dev"}", "people", "adoption", "ana"},
          {~p"/sessions/00000000-0000-4000-8000-000000000001", "people", "sessions", "00000000"},
          {~p"/tool-failures", "tooling", "mcp", "Tool failures"},
          {~p"/waste", "cost", "context", "Waste"},
          {~p"/labels", "people", "attention", "Labels"}
        ] do
      {:ok, view, _} = live(conn, path)

      assert has_element?(view, "#nav-#{group}-toggle[aria-current=true][aria-expanded=true]")

      assert has_element?(
               view,
               "#nav-#{group}-pages li[data-nav-label=#{parent}] #nav-drill[aria-current=page]",
               label
             )

      refute has_element?(view, "#nav-link-#{parent}[aria-current]")
    end
  end

  test "home is a leaf above the groups, with an icon for the collapsed sidebar", %{conn: conn} do
    {:ok, view, _} = live(admin(conn), ~p"/")

    assert has_element?(
             view,
             ~s(#nav-top li[data-nav-label=home] #nav-link-home[aria-current=page])
           )

    assert has_element?(view, "#nav-link-home .hero-home")
    refute has_element?(view, "#nav-top [data-nav-branch]")
    refute has_element?(view, "#nav-tree [aria-current=true]")
    refute has_element?(view, "#nav-tree #nav-link-home")

    {:ok, view, _} = live(admin(conn), ~p"/spend")
    refute has_element?(view, "#nav-link-home[aria-current]")
  end

  test "a workspace page opens the workspace branch", %{conn: conn} do
    {:ok, view, _} = live(admin(conn), ~p"/settings")

    assert has_element?(view, "#nav-workspace-toggle[aria-current=true]")
    assert has_element?(view, "#nav-link-settings[aria-current=page]")
    refute has_element?(view, "#nav-outcomes-toggle[aria-current]")
  end
end
