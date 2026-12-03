defmodule GearedWeb.SetupLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.{Accounts, Repo}
  alias Geared.Accounts.Scope
  alias Geared.Activity.Event

  test "puts the ingest token into every agent configuration", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")
    refute has_element?(lv, "#claude-session", "Authorization")
    # The address of the page, not the configured endpoint URL.
    assert has_element?(
             lv,
             "#claude-session",
             "OTEL_EXPORTER_OTLP_ENDPOINT=http://www.example.com"
           )

    lv |> form("#token-paste-form", %{"token" => "gt_abc"}) |> render_change()

    assert has_element?(
             lv,
             "#claude-session",
             ~s(OTEL_EXPORTER_OTLP_HEADERS="Authorization=Bearer gt_abc")
           )

    assert has_element?(lv, "#claude-hooks", "--token gt_abc")
    assert has_element?(lv, "#codex-config", ~s(headers = { "Authorization" = "Bearer gt_abc" }))
    assert has_element?(lv, "#gemini", "otlpHeaders")
    assert has_element?(lv, "#cursor", "--token gt_abc")
  end

  test "every Claude Code environment block asks for tool details", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")

    assert has_element?(lv, "#claude-session", "OTEL_LOG_TOOL_DETAILS=1")
    assert has_element?(lv, "#claude-settings", ~s("OTEL_LOG_TOOL_DETAILS": "1"))
    assert has_element?(lv, "#claude-managed", ~s("OTEL_LOG_TOOL_DETAILS": "1"))
  end

  test "each agent gets the hooks that its documentation lists, with a timeout of 3 s",
       %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")
    shared = ~w(PermissionRequest PostToolUse SessionEnd SessionStart Stop SubagentStart
                SubagentStop UserPromptSubmit)

    claude = snippet_json(lv, "#claude-hooks")["hooks"]
    assert Enum.sort(Map.keys(claude)) == Enum.sort(shared ++ ~w(Notification PostToolUseFailure))

    codex = snippet_json(lv, "#codex-hooks")["hooks"]
    assert Enum.sort(Map.keys(codex)) == Enum.sort(shared ++ ~w(Interrupt))
    assert [%{"hooks" => [%{"timeout" => 3}]}] = codex["Interrupt"]

    assert snippet_json(lv, "#claude-managed")["hooks"] == claude

    assert Enum.sort(Map.keys(snippet_json(lv, "#gemini")["hooks"])) ==
             ~w(AfterAgent AfterTool BeforeAgent Notification SessionEnd SessionStart)

    assert Enum.sort(Map.keys(snippet_json(lv, "#cursor")["hooks"])) ==
             ~w(afterAgentResponse afterShellExecution beforeSubmitPrompt postToolUse
                postToolUseFailure sessionEnd sessionStart stop)
  end

  test "the first token from the setup page is in the command, and data without it is refused",
       %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")
    assert has_element?(lv, "#waiting")

    lv |> element("#make-token") |> render_click()
    [_, token] = Regex.run(~r/Bearer (gt_[A-Za-z0-9_-]+)/, render(element(lv, "#claude-session")))

    assert post_logs(nil).status == 401
    assert post_logs(token).status == 200
    assert [%Event{}] = Repo.all(Event)
    assert Accounts.list_teams() == []
    refute has_element?(lv, "#claude-session", "team.name")

    send(lv.pid, {:ingested, "otel"})
    assert has_element?(lv, "#received")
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

  test "a member makes their own token, sees it once, and the commands have it", %{conn: conn} do
    {:ok, _, _} = Accounts.create_ingest_token(nil, %{name: "org"})
    ana = user_fixture(role: "member", email: "ana@acme.com")
    {:ok, lv, _html} = live(log_in_user(conn, ana), ~p"/setup")
    refute has_element?(lv, "#make-token")

    lv |> form("#own-token-form") |> render_submit()
    [_, token] = Regex.run(~r/Bearer (gt_[A-Za-z0-9_-]+)/, render(element(lv, "#claude-session")))
    assert has_element?(lv, "#new-token", token)
    assert has_element?(lv, "#claude-hooks", "--token #{token}")
    assert Accounts.ingest_stamp(token) == {:ok, %{"user.email" => "ana@acme.com"}}

    {:ok, lv, _html} = live(log_in_user(build_conn(), ana), ~p"/setup")
    refute has_element?(lv, "#new-token")
    assert has_element?(lv, "#own-tokens", "My token")
  end

  test "a person revokes their own token, and not the token of another person", %{conn: conn} do
    {:ok, bo_token, bo_record} =
      Accounts.create_ingest_token(user_fixture(role: "member"), %{name: "bo"})

    ana = user_fixture(role: "member")
    {:ok, lv, _html} = live(log_in_user(conn, ana), ~p"/setup")

    tokens =
      for name <- ["work laptop", "home laptop"] do
        html = lv |> form("#own-token-form", own_token: %{name: name}) |> render_submit()
        [token] = Regex.run(~r/gt_[A-Za-z0-9_-]{20,}/, html)
        token
      end

    [home, work] = Accounts.list_own_ingest_tokens(Scope.for_user(ana))
    assert has_element?(lv, "#own-token-#{work.id}", "Never")
    assert has_element?(lv, "#own-token-#{home.id}", "active")

    lv |> element("#own-token-#{work.id} button", "Revoke") |> render_click()
    assert has_element?(lv, "#own-token-#{work.id}", "revoked")
    assert post_logs(hd(tokens)).status == 401
    assert post_logs(List.last(tokens)).status == 200

    render_click(lv, "revoke_own", %{"id" => to_string(bo_record.id)})
    assert post_logs(bo_token).status == 200
  end

  defp snippet_json(lv, id) do
    lv
    |> element("#{id} pre code")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> Jason.decode!()
  end

  defp post_logs(token) do
    conn = put_req_header(build_conn(), "content-type", "application/json")
    conn = if token, do: put_req_header(conn, "authorization", "Bearer #{token}"), else: conn

    post(
      conn,
      ~p"/v1/logs",
      Jason.encode!(%{
        "resourceLogs" => [
          %{
            "scopeLogs" => [
              %{
                "logRecords" => [
                  %{
                    "timeUnixNano" => "1795611950000000000",
                    "body" => %{"stringValue" => "claude_code.api_request"},
                    "attributes" => [
                      %{"key" => "session.id", "value" => %{"stringValue" => "s1"}},
                      %{"key" => "request_id", "value" => %{"stringValue" => "r1"}}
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
