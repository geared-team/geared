defmodule GearedWeb.DemoTest do
  use GearedWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  if Application.compile_env(:geared, :cloud) do
    test "Cloud has no sample workspace route or setup action", %{conn: conn} do
      conn = log_in_user(conn, user_fixture(role: "admin"))
      {:ok, setup, _} = live(conn, "/setup")
      refute has_element?(setup, "#demo-form")

      assert :error =
               Phoenix.Router.route_info(GearedWeb.Router, "POST", "/setup/demo", "localhost")
    end
  else
    @tag timeout: 240_000
    test "an admin can explore and export samples, then return to an empty workspace", %{
      conn: conn
    } do
      # Finish the first build before the fixture takes a lock on the real users table.
      assert {:ok, :ready} = Geared.Demo.prepare()
      conn = log_in_user(conn, user_fixture(role: "admin"))
      {:ok, setup, _} = live(conn, "/setup")
      {:ok, first, _} = live(conn, "/settings/instance?setup=1")
      assert has_element?(first, "#preview-demo[href='/setup#setup-demo']")
      setup |> form("#demo-form") |> render_submit()
      render_async(setup, 180_000)
      assert has_element?(setup, "#demo-form[phx-trigger-action]")
      demo = follow_trigger_action(form(setup, "#demo-form"), conn)
      assert redirected_to(demo) == "/"
      assert get_session(demo, :demo)

      {:ok, home, _} = live(demo, "/")
      assert has_element?(home, "#demo-banner #exit-demo")
      refute has_element?(home, "#connect-first")
      {:ok, delivery, _} = live(demo, "/delivery")
      assert has_element?(delivery, "#delivery-total")
      refute has_element?(delivery, "#sync-button")
      refute has_element?(delivery, "#pull-requests-synced")
      render_click(delivery, "sync")
      refute has_element?(delivery, "#sync-result")
      {:ok, changes, _} = live(demo, "/changes")
      refute has_element?(changes, "#new-change")
      assert {:error, {:redirect, %{to: "/"}}} = live(demo, "/setup")
      assert {:error, {:redirect, %{to: "/"}}} = live(demo, "/admin")
      assert has_element?(delivery, ~s(a[href*="sample=1"]))
      assert response(get(demo, "/export/people"), 403)
      assert get(demo, "/export/people?sample=1") |> response(200) =~ "marco"
      refute get(conn, "/export/people") |> response(200) =~ "marco"

      real = delete(demo, "/setup/demo")
      assert redirected_to(real) == "/setup"
      refute get_session(real, :demo)
      assert response(get(real, "/export/people?sample=1"), 403)
      {:ok, home, _} = live(real, "/")
      refute has_element?(home, "#demo-banner")
      assert has_element?(home, "#connect-first")
    end

    test "a member cannot open a demo", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())
      {:ok, setup, _} = live(conn, "/setup")
      refute has_element?(setup, "#demo-form")
      assert response(post(conn, "/setup/demo"), 403)
    end
  end
end
