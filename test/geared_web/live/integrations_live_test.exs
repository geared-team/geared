defmodule GearedWeb.IntegrationsLiveTest do
  use GearedWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Geared.Accounts.User
  alias Geared.{Integrations, Repo}

  defp login(conn, role) do
    user =
      Repo.insert!(%User{
        email: "viewer@example.com",
        role: role,
        confirmed_at: DateTime.utc_now(:second)
      })

    log_in_user(conn, user)
  end

  if not Application.compile_env(:geared, :cloud) do
    test "setup can skip mail and sends tests only to the current admin", %{conn: conn} do
      conn = login(conn, "admin")
      {:ok, setup, _} = live(conn, ~p"/settings/integrations?setup=1")
      assert has_element?(setup, "#next-setup[href='/setup']")
      refute has_element?(setup, "#github")
      refute has_element?(setup, "#test-email")
      {:ok, laptop, _} = live(conn, ~p"/setup")
      assert has_element?(laptop, "#login-email-notice")

      previous = Application.fetch_env!(:geared, Geared.Mailer)
      on_exit(fn -> Application.put_env(:geared, Geared.Mailer, previous) end)

      Application.put_env(
        :geared,
        Geared.Mailer,
        Keyword.put(previous, :relay, "smtp.example.org")
      )

      {:ok, ready, _} = live(conn, ~p"/settings/integrations?setup=1")
      ready |> element("#test-email") |> render_click(%{"to" => "other@example.org"})
      assert_receive {:email, %{to: [{_, "viewer@example.com"}], subject: "Geared email test"}}
      {:ok, laptop, _} = live(conn, ~p"/setup")
      refute has_element?(laptop, "#login-email-notice")
    end
  end

  test "members cannot open the page", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/"}}} =
             live(login(conn, "member"), ~p"/settings/integrations")
  end

  test "an admin sees the override and can save and remove SMTP without showing credentials", %{
    conn: conn
  } do
    conn = login(conn, "admin")
    {:ok, view, _} = live(conn, ~p"/settings/integrations")
    assert has_element?(view, "#github-status", "GEARED_GITHUB_TOKEN")
    refute has_element?(view, "#github-form")
    assert has_element?(view, "#slack-settings[href='/settings']")

    view
    |> form("#smtp-form",
      smtp_secret: %{
        host: "mail.example.org",
        port: "587",
        username: "private-login",
        password: "private-pass",
        from: "sender@example.org"
      }
    )
    |> submit_form(conn)
    |> redirected_to()

    {:ok, view, _} = live(conn, ~p"/settings/integrations")

    assert has_element?(view, "#clear-smtp")
    refute has_element?(view, "#smtp-form input[value*='private']")
    assert Integrations.status(:smtp) == :saved
    view |> element("#clear-smtp") |> render_click()
    assert Integrations.status(:smtp) == :unset
  end

  test "the GitHub form replaces a token without echoing it", %{conn: conn} do
    github = Application.fetch_env!(:geared, :github)
    on_exit(fn -> Application.put_env(:geared, :github, github) end)
    Application.put_env(:geared, :github, token: nil)
    conn = login(conn, "admin")
    {:ok, view, _} = live(conn, ~p"/settings/integrations")

    for token <- ["first-token", "second-token"] do
      view
      |> form("#github-form", github_secret: %{token: token})
      |> submit_form(conn)
      |> redirected_to()

      assert Integrations.github_token() == token
      {:ok, saved, _} = live(conn, ~p"/settings/integrations")
      refute has_element?(saved, "#github-form input[value*='token']")
    end
  end
end
