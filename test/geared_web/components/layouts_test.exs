defmodule GearedWeb.LayoutsTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  @groups %{
    "outcomes" => ~w(overview delivery outcomes changes),
    "people" => ~w(people attention skills),
    "cost" => ~w(usage context),
    "tooling" => ~w(permissions configs drivers),
    "workspace" => ~w(setup settings admin)
  }

  test "an admin sees every group with its pages and the group of the page", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/usage")

    for {group, pages} <- @groups,
        page <- pages,
        do: assert(has_element?(view, "#nav-#{group} #nav-link-#{page}"))

    assert has_element?(view, "#nav-cost-heading[aria-current=true]")
    refute has_element?(view, "#nav-outcomes-heading[aria-current]")
    assert has_element?(view, "#nav-cost #nav-link-usage[aria-current=page]")
    refute has_element?(view, "#nav-link-context[aria-current]")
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

    assert has_element?(view, "#nav-tooling-heading[aria-current=true]")
    assert has_element?(view, "#nav-tooling #nav-link-drivers[aria-current=page]")
    assert has_element?(view, "#nav-workspace #nav-link-setup")
    refute has_element?(view, "#nav-link-settings")
    refute has_element?(view, "#nav-link-admin")
  end

  test "a member does not see the lead and admin pages", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture()), ~p"/changes")

    # The changes page has no range, so it names its path.
    assert has_element?(view, "#nav-outcomes-heading[aria-current=true]")
    assert has_element?(view, "#nav-outcomes #nav-link-changes[aria-current=page]")
    assert has_element?(view, "#nav-tooling #nav-link-permissions")
    refute has_element?(view, "#nav-link-drivers")
    refute has_element?(view, "#nav-link-admin")
    refute has_element?(view, "#nav-link-settings")
    assert has_element?(view, "#nav-link-setup")
    refute has_element?(view, "#range-row")
  end

  test "a drill page marks the group of the page above it", %{conn: conn} do
    {:ok, view, _} =
      live(log_in_user(conn, user_fixture(role: "admin")), ~p"/people/ana@acme.com")

    assert has_element?(view, "#nav-people-heading[aria-current=true]")
    refute has_element?(view, "#nav-link-people[aria-current]")
    refute has_element?(view, "#nav-workspace-heading[aria-current]")
  end

  test "a workspace page marks the workspace group", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/settings")

    assert has_element?(view, "#nav-workspace-heading[aria-current=true]")
    assert has_element?(view, "#nav-link-settings[aria-current=page]")
    refute has_element?(view, "#nav-outcomes-heading[aria-current]")
  end
end
