defmodule GearedWeb.FirstAdminControllerTest do
  use GearedWeb.ConnCase, async: true

  import Geared.AccountsFixtures
  alias Geared.Accounts
  alias GearedWeb.FirstAdminController

  defp path(code), do: ~p"/first-admin/#{code}"

  describe "without a person" do
    test "the setup code opens the page and adds a logged-in admin", %{conn: conn} do
      code = FirstAdminController.code()
      assert html_response(get(conn, path(code)), 200) =~ "first-admin-form"

      conn = post(conn, path(code), %{"admin" => %{"email" => "ana@acme.com"}})

      assert redirected_to(conn) == ~p"/"
      assert get_session(conn, :user_token)
      assert %{role: "admin"} = Accounts.get_user_by_email("ana@acme.com")
    end

    # ConnTest requests come from 127.0.0.1, so loopback alone opens nothing.
    test "a wrong code from 127.0.0.1 or with X-Forwarded-For gets a 404", %{conn: conn} do
      assert conn.remote_ip == {127, 0, 0, 1}
      assert get(conn, path("wrong")).status == 404

      forwarded = put_req_header(conn, "x-forwarded-for", "127.0.0.1")
      assert post(forwarded, path("wrong"), %{"admin" => %{"email" => "eve@x.com"}}).status == 404

      refute Accounts.users?()
    end
  end

  test "the page is gone once a person exists, also with the code", %{conn: conn} do
    user_fixture(%{role: "member"})
    code = FirstAdminController.code()

    assert get(conn, path(code)).status == 404
    assert post(conn, path(code), %{"admin" => %{"email" => "eve@x.com"}}).status == 404
    refute Accounts.get_user_by_email("eve@x.com")
  end
end
