defmodule GearedWeb.AdminLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.Accounts

  test "pages are open before the first person exists, and need a login after", %{conn: conn} do
    assert {:ok, _lv, _html} = live(conn, ~p"/")

    user_fixture()
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/")
    assert redirected_to(get(conn, ~p"/people")) == ~p"/users/log-in"
  end

  test "an admin invites a person and puts them in a team", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, lv, _html} = live(conn, ~p"/admin")

    lv |> form("#team-form", team: %{name: "platform"}) |> render_submit()

    lv
    |> form("#invite-form", invite: %{email: "ana@example.com", role: "lead"})
    |> render_submit()

    assert_received {:email, %{to: [{"", "ana@example.com"}]}}

    ana = Accounts.get_user_by_email("ana@example.com")
    [team] = Accounts.list_teams()

    lv
    |> form("#member-#{ana.id}", row: %{user_id: ana.id, team_id: team.id})
    |> render_change()

    assert %{role: "lead", teams: ["platform"]} = Accounts.scope_for(ana)
  end
end
