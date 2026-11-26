defmodule GearedWeb.UserLive.LoginTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  test "sends a magic link to an invited person", %{conn: conn} do
    user = user_fixture()
    {:ok, lv, _html} = live(conn, ~p"/users/log-in")

    {:ok, _lv, html} =
      form(lv, "#login_form_magic", user: %{email: user.email})
      |> render_submit()
      |> follow_redirect(conn, ~p"/users/log-in")

    assert html =~ "If an admin invited this email"
    assert Geared.Repo.get_by!(Geared.Accounts.UserToken, user_id: user.id).context == "login"
  end

  test "does not tell if an email is unknown", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/users/log-in")

    {:ok, _lv, html} =
      form(lv, "#login_form_magic", user: %{email: "nobody@example.com"})
      |> render_submit()
      |> follow_redirect(conn, ~p"/users/log-in")

    assert html =~ "If an admin invited this email"
    refute_received {:email, _}
  end
end
