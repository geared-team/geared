defmodule GearedWeb.LayoutsTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  @groups %{
    "outcomes" => ~w(overview delivery outcomes changes),
    "people" => ~w(people attention skills),
    "cost" => ~w(usage context),
    "tooling" => ~w(permissions configs drivers)
  }

  test "an admin sees every group with its pages and the group of the page", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/usage")

    for {group, pages} <- @groups, page <- pages do
      assert has_element?(view, "#nav-#{group}-button[aria-expanded=false]")
      assert has_element?(view, "#nav-#{group}-menu #nav-link-#{page}")
      assert has_element?(view, "#nav-phone-#{group} #nav-phone-link-#{page}")
    end

    for page <- ~w(setup settings admin),
        do: assert(has_element?(view, "#nav-phone-link-#{page}"))

    assert has_element?(view, "#nav-cost-button[aria-current]")
    refute has_element?(view, "#nav-outcomes-button[aria-current]")
    assert has_element?(view, "#nav-cost-menu #nav-link-usage[aria-current=page]")
    assert has_element?(view, "#nav-link-admin")
    assert has_element?(view, "#nav-phone-button[aria-controls=nav-phone]")

    for id <- ~w(nav-phone-user nav-phone-log-out nav-phone-theme),
        do: assert(has_element?(view, "#nav-phone ##{id}"))
  end

  test "a member does not see the lead and admin pages", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture()), ~p"/changes")

    # The changes page has no range, so it names its path.
    assert has_element?(view, "#nav-outcomes-button[aria-current]")
    assert has_element?(view, "#nav-outcomes-menu #nav-link-changes[aria-current=page]")
    assert has_element?(view, "#nav-tooling-menu #nav-link-permissions")
    refute has_element?(view, "#nav-link-drivers")
    refute has_element?(view, "#nav-phone-link-drivers")
    refute has_element?(view, "#nav-link-admin")
    refute has_element?(view, "#nav-link-settings")
    refute has_element?(view, "#nav-phone-link-settings")
    assert has_element?(view, "#nav-link-setup")
  end

  test "a drill page marks the group of the page above it", %{conn: conn} do
    {:ok, view, _} =
      live(log_in_user(conn, user_fixture(role: "admin")), ~p"/people/ana@acme.com")

    assert has_element?(view, "#nav-people-button[aria-current]")
    refute has_element?(view, "#nav-link-people[aria-current]")
  end
end
