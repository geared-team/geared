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

  test "a stale organization form cannot save a key in the current workspace", %{conn: conn} do
    conn = login(conn, "admin")

    response =
      post(conn, ~p"/settings/integrations", %{
        "workspace" => "another",
        "chatgpt_secret" => %{"token" => "synthetic"}
      })

    assert redirected_to(response) == "/settings/integrations"
    assert Integrations.status(:chatgpt) == :unset
  end

  test "only admins can read organization costs", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/"}}} = live(login(conn, "lead"), ~p"/spend/providers")
  end

  test "monthly reports isolate failures, replace the selected month and respect disconnection",
       %{conn: conn} do
    client = Geared.Billing.Client
    previous = Application.get_env(:geared, client, [])
    on_exit(fn -> Application.put_env(:geared, client, previous) end)

    Application.put_env(:geared, client,
      plug: fn req ->
        case req.host do
          "api.chatgpt.com" ->
            if req.query_params["start_time"] == "1767225600" do
              charge = %{
                object: "workspace.usage.result",
                start_time: 1_767_225_600,
                end_time: 1_767_312_000,
                totals: %{credits: "1.3375"}
              }

              Req.Test.json(req, %{
                data: [charge, charge],
                has_more: false
              })
            else
              Req.Test.json(req, %{data: [], has_more: false})
            end

          "api.anthropic.com" ->
            Plug.Conn.send_resp(req, 403, "")
        end
      end
    )

    conn = login(conn, "admin")

    for {provider, _} <- Integrations.providers() do
      {:ok, view, _} = live(conn, ~p"/settings/integrations")

      fields = %{"token" => "synthetic-secret"}

      fields =
        if provider == :chatgpt, do: Map.put(fields, "workspace_id", "ws_123"), else: fields

      view
      |> form("##{provider}-form", %{"#{provider}_secret" => fields})
      |> submit_form(conn)
      |> redirected_to()

      assert Integrations.status(provider) == :saved

      refute Repo.get!(Geared.Integrations.Setting, to_string(provider)).ciphertext =~
               "synthetic-secret"
    end

    {:ok, view, _} = live(conn, ~p"/spend/providers?month=2026-01")
    render_async(view)
    assert has_element?(view, "#costs-chatgpt", "2.675 credits")
    assert has_element?(view, "#costs-claude", "Check the key")
    view |> element("#previous-month") |> render_click()
    render_async(view)
    assert has_element?(view, "#costs-chatgpt", "No usage reported")
    refute has_element?(view, "#costs-chatgpt", "2.675")

    {:ok, settings, _} = live(conn, ~p"/settings/integrations")
    settings |> element("#clear-chatgpt") |> render_click()
    {:ok, report, _} = live(conn, ~p"/spend/providers")
    render_async(report)
    assert has_element?(report, "#costs-chatgpt", "Connect ChatGPT Enterprise")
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
