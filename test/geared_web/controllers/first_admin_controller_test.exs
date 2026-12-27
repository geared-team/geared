defmodule GearedWeb.FirstAdminControllerTest do
  use GearedWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import Geared.AccountsFixtures
  alias Geared.Accounts
  alias GearedWeb.FirstAdminController

  defp path(code), do: ~p"/first-admin/#{code}"

  describe "secure setup" do
    setup do
      previous = Application.fetch_env(:geared, :secure_setup)
      Application.put_env(:geared, :secure_setup, true)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:geared, :secure_setup, value)
          :error -> Application.delete_env(:geared, :secure_setup)
        end
      end)
    end

    test "anonymous browser and LiveView requests go to setup until a user exists", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/")) == "/first-admin"

      socket = %Phoenix.LiveView.Socket{
        endpoint: @endpoint,
        assigns: %{__changed__: %{}, flash: %{}}
      }

      assert {:halt, socket} =
               GearedWeb.UserAuth.on_mount(:require_authenticated, %{}, %{}, socket)

      assert {:redirect, %{to: "/first-admin"}} = socket.redirected

      user_fixture(role: "member")
      assert redirected_to(get(conn, ~p"/")) == ~p"/users/log-in"
      assert capture_io(&FirstAdminController.log_link/0) == ""
    end

    test "the public page only gives instructions", %{conn: conn} do
      page = get(conn, "/first-admin") |> html_response(200)
      assert page =~ "docker compose exec geared bin/geared-server setup"
      refute page =~ "secret="
      refute page =~ "first-admin-form"

      user_fixture(role: "member")
      assert get(conn, "/first-admin").status == 404
    end

    test "the operator link overrides the previous destination and closes after setup", %{
      conn: conn
    } do
      link = capture_io(&FirstAdminController.log_link/0) |> String.trim() |> URI.parse()
      assert link.path == "/first-admin/setup"
      path = link.path <> "?" <> link.query
      page = get(conn, path) |> html_response(200) |> LazyHTML.from_document()
      assert [^path] = page |> LazyHTML.query("#first-admin-form") |> LazyHTML.attribute("action")

      conn = init_test_session(conn, %{user_return_to: "/spend"})
      conn = post(conn, path, %{"admin" => %{"email" => "ana@example.com"}})
      assert redirected_to(conn) == "/settings/instance?setup=1"

      assert {%{role: "admin"}, _} =
               Accounts.get_user_by_session_token(get_session(conn, :user_token))

      assert post(recycle(conn), path, %{"admin" => %{"email" => "eve@example.com"}}).status ==
               404
    end

    test "ingestion requires a valid token even before setup", %{conn: conn} do
      assert post(conn, ~p"/v1/hooks", %{}).status == 401
      assert {:ok, token, _} = Accounts.create_ingest_token(nil, %{name: "existing"})
      assert {:ok, %{}} = Accounts.ingest_stamp(token)
    end
  end

  test "an expired code cannot open or submit the form", %{conn: conn} do
    expired =
      Phoenix.Token.sign(@endpoint, "geared first admin", :first_admin,
        signed_at: System.system_time(:second) - 901
      )

    assert get(conn, path(expired)).status == 404
    assert post(conn, path(expired), %{"admin" => %{"email" => "eve@example.com"}}).status == 404
    refute Accounts.users?()
  end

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
