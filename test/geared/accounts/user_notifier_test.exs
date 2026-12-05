defmodule Geared.Accounts.UserNotifierTest do
  use Geared.DataCase, async: true

  import Geared.AccountsFixtures
  alias Geared.Accounts

  test "the invitation names the admin who sent it, and replies go to that admin" do
    {:ok, _user} =
      Accounts.invite_user(
        %{email: "ana@example.com", role: "member"},
        &"https://geared.test/users/log-in/#{&1}",
        "george@example.com"
      )

    assert_received {:email, email}
    assert email.reply_to == {"", "george@example.com"}
    assert [_, url] = Regex.run(~r{(https://geared\.test/users/log-in/\S+)}, email.text_body)

    for body <- [email.html_body, email.text_body] do
      assert body =~ "george@example.com"
      assert body =~ url
    end
  end

  test "a login email has the time in its subject and the same link in both parts" do
    user = user_fixture()

    Accounts.deliver_login_instructions(user, &"https://geared.test/users/log-in/#{&1}")

    assert_received {:email, %{subject: "Log in" <> _} = email}
    assert email.subject =~ ~r/^Log in to Geared \(\d\d:\d\d UTC\)$/
    assert [_, url] = Regex.run(~r{(https://geared\.test/users/log-in/\S+)}, email.text_body)
    assert email.html_body =~ ~s(href="#{url}")
    assert email.html_body =~ user.email
  end
end
