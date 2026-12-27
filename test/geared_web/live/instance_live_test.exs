defmodule GearedWeb.InstanceLiveTest do
  use GearedWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Instance}

  test "the system page reports pending work without naming sessions", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))
    Geared.Rollups.enqueue(["private-session", "another-session"])
    {:ok, view, _} = live(conn, ~p"/settings/system")
    assert has_element?(view, "#system-ingest", "2 sessions")
    assert has_element?(view, "#system-integrations", "Disabled")
    refute has_element?(view, "#system-ingest", "private-session")
  end

  test "invalid addresses and zones do not overwrite the workspace", %{conn: conn} do
    user = user_fixture(role: "admin")
    conn = log_in_user(conn, user)
    {:ok, view, _} = live(conn, ~p"/settings/instance")

    view
    |> form("#instance-form", instance: %{name: "Acme", base_url: "https://app.example.org/"})
    |> render_submit()

    assert Instance.setting().base_url == "https://app.example.org"

    for attrs <- [
          %{timezone: "Bad/Zone"},
          %{base_url: "https://user@example.org/path"},
          %{ingest_url: "http://example.org"}
        ] do
      view |> form("#instance-form", instance: Map.put(attrs, :name, "Other")) |> render_submit()
      assert Instance.setting().name == "Acme"
    end

    assert [%{email: email}] = Instance.recent()
    assert email == user.email
    {:ok, audit, _} = live(conn, ~p"/settings/audit")
    assert has_element?(audit, "#audit-entries", email)
  end

  test "a demoted admin cannot use an open tab to regain access", %{conn: conn} do
    user = user_fixture(role: "admin")
    user_fixture(role: "admin")
    conn = log_in_user(conn, user)
    {:ok, view, _} = live(conn, ~p"/admin")
    {:ok, _} = Accounts.update_user_role(user, "member")
    render_click(view, "set_role", %{"row" => %{"user_id" => user.id, "role" => "admin"}})
    assert_redirect(view, "/")
    refute Accounts.admin?(user)
    assert {:error, :forbidden} = Instance.save(user, %{"name" => "Other"})
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/settings/system")
  end
end
