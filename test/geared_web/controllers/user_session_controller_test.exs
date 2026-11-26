defmodule GearedWeb.UserSessionControllerTest do
  use GearedWeb.ConnCase, async: true

  import Geared.AccountsFixtures
  alias Geared.Accounts

  describe "POST /users/log-in" do
    test "confirms an invited person and logs them in", %{conn: conn} do
      user = unconfirmed_user_fixture()
      {token, _hashed_token} = generate_user_magic_link_token(user)

      conn = post(conn, ~p"/users/log-in", %{"user" => %{"token" => token}})

      assert get_session(conn, :user_token)
      assert redirected_to(conn) == ~p"/"
      assert Accounts.get_user!(user.id).confirmed_at

      response = conn |> get(~p"/") |> html_response(200)
      assert response =~ user.email
      assert response =~ ~p"/users/log-out"
    end

    test "redirects to the login page when the link is invalid", %{conn: conn} do
      conn = post(conn, ~p"/users/log-in", %{"user" => %{"token" => "invalid"}})

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "The link is invalid or it has expired."

      assert redirected_to(conn) == ~p"/users/log-in"
    end
  end

  describe "DELETE /users/log-out" do
    test "logs the user out", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> delete(~p"/users/log-out")
      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, :user_token)
    end
  end
end
