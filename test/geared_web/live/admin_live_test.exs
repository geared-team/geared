defmodule GearedWeb.AdminLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.Accounts

  test "pages are open before the first person exists, and need a login after", %{conn: conn} do
    assert {:ok, _lv, _html} = live(conn, ~p"/")

    user_fixture()
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/")
    assert redirected_to(get(conn, ~p"/adoption")) == ~p"/users/log-in"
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

    assert %{role: "lead", teams: [%{name: "platform"}]} = Accounts.get_user!(ana.id)
    assert Accounts.teams?()
  end

  test "an admin makes a token without a team while the org has no teams", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, lv, _html} = live(conn, ~p"/admin")
    refute has_element?(lv, "#token_team_id")

    html = lv |> form("#token-form", token: %{name: "org"}) |> render_submit()

    [token] = Regex.run(~r/gt_[A-Za-z0-9_-]+/, html)
    assert Accounts.ingest_stamp(token) == {:ok, %{}}
    refute Accounts.teams?()
  end

  test "an admin makes a token, sees it once and revokes it", %{conn: conn} do
    team = team_fixture("platform")
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, lv, _html} = live(conn, ~p"/admin")

    html =
      lv |> form("#token-form", token: %{team_id: team.id, name: "laptops"}) |> render_submit()

    [token] = Regex.run(~r/gt_[A-Za-z0-9_-]+/, html)
    assert Accounts.ingest_stamp(token) == {:ok, %{"team.name" => "platform"}}

    [record] = Accounts.list_ingest_tokens()
    lv |> element("#token-#{record.id} button", "Revoke") |> render_click()
    refute has_element?(lv, "#new-token")
    assert Accounts.ingest_stamp(token) == :error
  end
end
