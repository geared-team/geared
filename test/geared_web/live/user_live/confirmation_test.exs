defmodule GearedWeb.UserLive.ConfirmationTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.Accounts

  test "logs an invited person in once with the link", %{conn: conn} do
    user = unconfirmed_user_fixture()
    token = extract_user_token(&Accounts.deliver_login_instructions(user, &1))

    {:ok, lv, _html} = live(conn, ~p"/users/log-in/#{token}")
    form = form(lv, "#login_form", %{"user" => %{"token" => token}})
    render_submit(form)
    conn = follow_trigger_action(form, conn)

    assert get_session(conn, :user_token)
    assert redirected_to(conn) == ~p"/"
    assert Accounts.get_user!(user.id).confirmed_at

    conn = build_conn()

    {:ok, _lv, html} =
      live(conn, ~p"/users/log-in/#{token}") |> follow_redirect(conn, ~p"/users/log-in")

    assert html =~ "The link is invalid or it has expired"
  end
end
