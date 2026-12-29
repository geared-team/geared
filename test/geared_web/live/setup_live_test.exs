defmodule GearedWeb.SetupLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.{Accounts, Repo}
  alias Geared.Activity.Event

  test "keeps pasted tokens in telemetry settings and out of commands", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")
    refute has_element?(lv, "#claude-session", "Authorization")
    # The address of the page, not the configured endpoint URL.
    assert has_element?(
             lv,
             "#claude-session",
             "OTEL_EXPORTER_OTLP_ENDPOINT=http://www.example.com"
           )

    lv |> form("#token-paste-form", %{"token" => "gt_abc"}) |> render_change()

    assert has_element?(lv, "#install-client", "brew install geared-team/tap/geared-cli")
    assert has_element?(lv, "#install-client", "--token-stdin")
    refute has_element?(lv, "#install-client", "gt_abc")
    assert has_element?(lv, "#claude-session", "read -rs")
    refute has_element?(lv, "#claude-session", "gt_abc")
    refute has_element?(lv, "#codex-session", "gt_abc")

    lv |> element("#setup-tab-more") |> render_click()
    assert has_element?(lv, "#client", "--token-stdin")
    refute has_element?(lv, "#client", "gt_abc")
    assert has_element?(lv, "#claude-settings", "Authorization=Bearer gt_abc")
    assert Map.keys(snippet_json(lv, "#claude-settings")) == ["env"]

    for signal <- ~w(logs metrics) do
      assert has_element?(
               lv,
               "#codex-config",
               ~s(/v1/#{signal}", protocol = "binary", headers = { "Authorization" = "Bearer gt_abc" })
             )
    end

    assert snippet_json(lv, "#gemini")["telemetry"]["otlpHeaders"]["Authorization"] ==
             "Bearer gt_abc"

    for id <- ~w(#claude-hooks #codex-hooks #gemini #cursor) do
      hooks = snippet_json(lv, id)["hooks"] |> JSON.encode!()
      assert hooks =~ "geared hook"
      refute hooks =~ "gt_abc"
      refute hooks =~ "--token"
    end

    refute has_element?(lv, "#opencode", "--token")
  end

  test "every Claude Code environment block asks for tool details", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")

    assert has_element?(lv, "#claude-session", "OTEL_LOG_TOOL_DETAILS=1")
    lv |> element("#setup-tab-more") |> render_click()
    assert has_element?(lv, "#claude-settings", ~s("OTEL_LOG_TOOL_DETAILS": "1"))
  end

  test "an admin can open the console settings before creating a personal token", %{conn: conn} do
    {:ok, lv, _html} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/setup")

    assert has_element?(lv, ~s(#setup-rollout-link[href="/admin/rollout#rollout"]))
    assert has_element?(lv, "#own-token-form")
  end

  if Application.compile_env(:geared, :cloud) do
    test "Cloud admins do not see the Community checklist", %{conn: conn} do
      {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/setup")
      refute has_element?(view, "#setup-checklist")
    end
  else
    test "the checklist follows active tokens and incoming events independently", %{conn: conn} do
      {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/setup")
      assert has_element?(view, "#check-token[data-done=false]")
      assert has_element?(view, "#check-event[data-done=false]")
      refute has_element?(view, "#skip-token")

      view |> form("#own-token-form") |> render_submit()
      assert has_element?(view, "#check-token[data-done=true]")
      [_, token] = Regex.run(~r/(gt_[A-Za-z0-9_-]+)/, render(element(view, "#new-token")))
      assert post_logs(token).status == 200
      send(view.pid, {:ingested, "otel"})
      assert has_element?(view, "#check-event[data-done=true]")

      [record] = Accounts.list_ingest_tokens()
      Accounts.revoke_ingest_token(record.id)
      send(view.pid, :refresh_checklist)
      assert has_element?(view, "#check-token[data-done=false]")
      assert has_element?(view, "#check-event[data-done=true]")
    end

    test "rollout counts teammates separately from the admin and counts each sender once", %{
      conn: conn
    } do
      admin = user_fixture(role: "admin")
      member = user_fixture(role: "member")
      unconfirmed_user_fixture()
      {:ok, token, _} = Accounts.create_ingest_token(admin, %{name: "Admin"})
      assert post_logs(token).status == 200
      {:ok, view, _} = live(log_in_user(conn, admin), ~p"/setup")
      assert has_element?(view, "#team-progress", "1 of 2 signed in")
      assert has_element?(view, "#check-teammate-event[data-done=false]")

      {:ok, token, _} = Accounts.create_ingest_token(member, %{name: "Laptop"})
      assert post_logs(token, "s2").status == 200
      assert post_logs(token, "s3").status == 200
      Repo.update!(Ecto.Changeset.change(member, email: String.upcase(member.email)))
      send(view.pid, :refresh_checklist)
      assert has_element?(view, "#check-teammate-event[data-done=true]")
      assert has_element?(view, "#team-progress", "1 of 2 sent agent data")

      Repo.update_all(Event, set: [time: DateTime.add(DateTime.utc_now(), -31, :day)])
      send(view.pid, :refresh_checklist)
      assert has_element?(view, "#team-progress", "0 of 2 sent agent data")
      assert has_element?(view, "#check-sign-in[data-done=true]")
    end

    test "optional steps follow changes from another tab", %{conn: conn} do
      admin = user_fixture(role: "admin")
      {:ok, view, _} = live(log_in_user(conn, admin), ~p"/setup")
      assert has_element?(view, "#skip-invite[data-user='#{admin.id}']")
      assert has_element?(view, "#skip-smtp")
      assert has_element?(view, "#check-github[data-done=true]")

      unconfirmed_user_fixture()

      {:ok, _} =
        Geared.Integrations.save(admin, :smtp, %{
          "host" => "smtp.example.com",
          "port" => "587",
          "username" => "admin",
          "password" => "private-password",
          "from" => "admin@example.com"
        })

      send(view.pid, :refresh_checklist)
      assert has_element?(view, "#check-invite[data-done=true]")
      assert has_element?(view, "#check-sign-in[data-done=false]")
      assert has_element?(view, "#check-smtp[data-done=true]")
      refute has_element?(view, "#skip-smtp")
      refute has_element?(view, "#setup-checklist", "private-password")
    end
  end

  test "a member sees only the steps for their own laptop", %{conn: conn} do
    {:ok, _, _} = Accounts.create_ingest_token(nil, %{name: "org"})
    conn = log_in_user(conn, user_fixture(role: "member"))
    {:ok, lv, _html} = live(conn, ~p"/setup")

    assert has_element?(lv, "#own-token-form")
    refute has_element?(lv, "#setup-checklist")
    refute has_element?(lv, "#claude-managed")
    refute has_element?(lv, "#github")
    refute has_element?(lv, ~s(a[href^="/admin/rollout"]))
  end

  test "each agent gets the hooks that its documentation lists, with a timeout of 3 s",
       %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup/more")
    shared = ~w(PermissionRequest PostToolUse SessionEnd SessionStart Stop SubagentStart
                SubagentStop UserPromptSubmit Interrupt PreCompact PostCompact)

    claude = snippet_json(lv, "#claude-hooks")["hooks"]

    assert Enum.sort(Map.keys(claude)) ==
             Enum.sort(shared ++ ~w(Notification PostToolUseFailure StopFailure))

    codex = snippet_json(lv, "#codex-hooks")["hooks"]
    assert Enum.sort(Map.keys(codex)) == Enum.sort(shared)
    assert [%{"hooks" => [%{"timeout" => 3}]}] = codex["Interrupt"]

    assert Enum.sort(Map.keys(snippet_json(lv, "#gemini")["hooks"])) ==
             ~w(AfterAgent AfterTool BeforeAgent Notification SessionEnd SessionStart)

    assert Enum.sort(Map.keys(snippet_json(lv, "#cursor")["hooks"])) ==
             ~w(afterAgentResponse afterShellExecution beforeSubmitPrompt postToolUse
                postToolUseFailure sessionEnd sessionStart stop)
  end

  test "the first token authenticates events and data without it is refused",
       %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")
    assert has_element?(lv, "#waiting")
    refute has_element?(lv, "#setup-github-star")

    lv |> element("#make-token") |> render_click()
    [_, token] = Regex.run(~r/(gt_[A-Za-z0-9_-]+)/, render(element(lv, "#new-token")))

    assert post_logs(nil).status == 401
    assert post_logs(token).status == 200
    assert [%Event{}] = Repo.all(Event)
    assert Accounts.list_teams() == []
    refute has_element?(lv, "#claude-session", "team.name")

    send(lv.pid, {:ingested, "otel"})
    assert has_element?(lv, "#received")
    refute has_element?(lv, "#setup-github-star")
  end

  test "a member cannot make the first token, and an admin can", %{conn: conn} do
    {:ok, lv, _html} = live(log_in_user(conn, user_fixture(role: "member")), ~p"/setup")
    refute has_element?(lv, "#make-token")
    refute has_element?(lv, "#own-token-form")
    assert has_element?(lv, "#tokens-off")

    render_click(lv, "make_token", %{})
    refute Accounts.ingest_tokens?()

    admin = user_fixture(role: "admin")
    {:ok, lv, _html} = live(log_in_user(build_conn(), admin), ~p"/setup")
    lv |> form("#own-token-form", own_token: %{name: "work laptop"}) |> render_submit()
    assert [%{user_id: user_id, name: "work laptop"}] = Accounts.list_ingest_tokens()
    assert user_id == admin.id
  end

  test "a member sees their new token once and the hooks omit it", %{conn: conn} do
    {:ok, _, _} = Accounts.create_ingest_token(nil, %{name: "org"})
    ana = user_fixture(role: "member", email: "ana@acme.com")
    {:ok, lv, _html} = live(log_in_user(conn, ana), ~p"/setup")
    refute has_element?(lv, "#make-token")

    lv |> form("#own-token-form") |> render_submit()
    [_, token] = Regex.run(~r/(gt_[A-Za-z0-9_-]+)/, render(element(lv, "#new-token")))
    assert has_element?(lv, "#new-token", token)
    lv |> element("#setup-tab-more") |> render_click()
    refute has_element?(lv, "#claude-hooks", token)
    assert Accounts.ingest_stamp(token) == {:ok, %{"user.email" => "ana@acme.com"}}

    {:ok, lv, _html} = live(log_in_user(build_conn(), ana), ~p"/setup")
    refute has_element?(lv, "#new-token")
    assert has_element?(lv, ~s(#own-tokens-link a[href="/account"]), "See or revoke them")
    assert has_element?(lv, "#own-tokens-link", "1 active token.")
  end

  test "the session shortcut follows personal events and excludes shared sessions", %{conn: conn} do
    user = user_fixture(role: "admin")
    {:ok, token, _} = Accounts.create_ingest_token(user, %{name: "Laptop"})
    {:ok, view, _} = live(log_in_user(conn, user), ~p"/setup")
    assert post_logs(token).status == 200
    send(view.pid, {:ingested, "otel"})
    assert has_element?(view, ~s(#open-session[href="/sessions/s1"]))

    other = user_fixture(role: "member")
    {:ok, second, _} = Accounts.create_ingest_token(other, %{name: "Other"})
    assert post_logs(second, "s2").status == 200
    send(view.pid, {:ingested, "otel"})
    assert has_element?(view, ~s(#open-session[href="/sessions/s1"]))

    assert post_logs(second, "s1").status == 200
    send(view.pid, {:ingested, "otel"})
    refute has_element?(view, "#open-session")
  end

  defp snippet_json(lv, id) do
    lv
    |> element("#{id} pre code")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> JSON.decode!()
  end

  defp post_logs(token, id \\ "s1") do
    conn = put_req_header(build_conn(), "content-type", "application/json")
    conn = if token, do: put_req_header(conn, "authorization", "Bearer #{token}"), else: conn

    post(
      conn,
      ~p"/v1/logs",
      JSON.encode!(%{
        "resourceLogs" => [
          %{
            "scopeLogs" => [
              %{
                "logRecords" => [
                  %{
                    "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                    "body" => %{"stringValue" => "claude_code.api_request"},
                    "attributes" => [
                      %{"key" => "session.id", "value" => %{"stringValue" => id}},
                      %{
                        "key" => "request_id",
                        "value" => %{"stringValue" => Ecto.UUID.generate()}
                      }
                    ]
                  }
                ]
              }
            ]
          }
        ]
      })
    )
  end
end
