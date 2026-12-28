defmodule GearedWeb.UserLive.RecoveryTest do
  use GearedWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.{Accounts, Instance, Mailer, Release, Repo}
  alias Geared.Accounts.UserToken

  setup do
    mail = Application.fetch_env!(:geared, Mailer)
    on_exit(fn -> Application.put_env(:geared, Mailer, mail) end)
    Application.put_env(:geared, Mailer, adapter: nil)
    {:ok, admin} = Accounts.create_first_admin("admin@example.com")
    %{admin: admin}
  end

  test "without SMTP only the terminal issues a link and it works once", %{
    admin: admin,
    conn: conn
  } do
    assert {:error, :smtp_not_configured} =
             Accounts.deliver_login_instructions(admin, &Function.identity/1)

    refute Repo.exists?(UserToken)

    previous_level = Logger.level()
    on_exit(fn -> Logger.configure(level: previous_level) end)
    Logger.configure(level: :info)

    {url, logs} =
      with_log(fn -> capture_io(fn -> Release.server(:admin_recover) end) end)

    url = String.trim(url)
    assert String.starts_with?(url, Instance.base_url() <> "/users/log-in/confirm?secret=")
    %{"secret" => token} = URI.decode_query(URI.parse(url).query)
    refute logs =~ token
    refute_received {:email, _}
    assert [%{action: action}] = Instance.recent()
    assert action == "Issued a recovery link for admin ID #{admin.id}"

    {{:ok, view, _}, request_logs} =
      with_log(fn -> live(conn, String.replace_prefix(url, Instance.base_url(), "")) end)

    assert request_logs =~ "GET /users/log-in/confirm"
    refute request_logs =~ token
    form = form(view, "#login_form")
    render_submit(form)
    {conn, submit_logs} = with_log(fn -> follow_trigger_action(form, conn) end)
    assert submit_logs =~ "POST /users/log-in"
    refute submit_logs =~ token
    assert {%{id: id}, _} = Accounts.get_user_by_session_token(get_session(conn, :user_token))
    assert id == admin.id
    assert {:error, :not_found} = Accounts.login_user_by_magic_link(token)
  end

  test "recovery needs an address when multiple admins exist", %{admin: admin} do
    unconfirmed_user_fixture(role: "member", email: "member@example.com")
    unconfirmed_user_fixture(role: "admin", email: "another@example.com")

    assert capture_io(fn -> Release.server(:admin_list) end) ==
             "admin@example.com\nanother@example.com\n"

    assert_raise RuntimeError, ~r/admin list/, fn -> Release.server(:admin_recover) end
    refute Repo.exists?(UserToken)
    url = capture_io(fn -> Release.server({:admin_recover, admin.email}) end)
    token = URI.decode_query(URI.parse(String.trim(url)).query)["secret"]
    assert Accounts.get_user_by_magic_link_token(token).id == admin.id
  end

  test "an empty instance cannot issue a recovery link", %{admin: admin} do
    Repo.delete!(admin)
    assert_raise RuntimeError, ~r/No admin accounts/, fn -> Release.server(:admin_recover) end
    refute Repo.exists?(UserToken)
  end

  test "a new link replaces the previous one and expires after 15 minutes", %{admin: admin} do
    old = recover(admin)
    token = recover(admin)
    refute Accounts.get_user_by_magic_link_token(old)
    assert Accounts.get_user_by_magic_link_token(token)
    offset_user_token(Repo.one!(UserToken).token, -16, :minute)
    assert {:error, :not_found} = Accounts.login_user_by_magic_link(token)
  end

  test "only current admins can receive and use recovery links", %{admin: admin} do
    {:ok, _} =
      Accounts.invite_user(%{email: "second@example.com", role: "admin"}, &Function.identity/1)

    token = recover(admin)
    {:ok, _} = Accounts.update_user_role(admin, "member")
    assert {:error, :not_found} = Accounts.login_user_by_magic_link(token)

    for email <- [admin.email, "unknown@example.com"] do
      assert_raise RuntimeError, ~r/existing admin/, fn ->
        Release.server({:admin_recover, email})
      end
    end
  end

  defp recover(admin) do
    {:ok, url} = Accounts.recover_admin(admin.email)
    URI.decode_query(URI.parse(url).query)["secret"]
  end
end
