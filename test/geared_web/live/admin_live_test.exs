defmodule GearedWeb.AdminLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.Accounts

  test "pages are open before the first person exists, and need a login after", %{conn: conn} do
    assert {:ok, _lv, _html} = live(conn, ~p"/")

    user_fixture()
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/")
    assert redirected_to(get(conn, ~p"/adoption")) == ~p"/users/log-in"
  end

  test "an admin invites a person and puts them in a team", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, lv, _html} = live(conn, ~p"/admin")

    lv |> form("#team-form", team: %{name: "platform"}) |> render_submit()

    lv
    |> form("#invite-form", invite: %{email: "ana@example.com", role: "lead"})
    |> render_submit()

    assert_received {:email, %{to: [{"", "ana@example.com"}]}}

    ana = Accounts.get_user_by_email("ana@example.com")
    [team] = Accounts.list_teams()

    lv
    |> form("#member-#{ana.id}", row: %{user_id: ana.id, team_id: team.id})
    |> render_change()

    assert %{role: "lead", teams: [%{name: "platform"}]} = Accounts.get_user!(ana.id)
    assert Accounts.teams?()
  end

  test "an admin makes a token without a team while the org has no teams", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, lv, _html} = live(conn, ~p"/admin/rollout")
    refute has_element?(lv, "#token_team_id")

    html = lv |> form("#token-form", token: %{name: "org"}) |> render_submit()

    [token] = Regex.run(~r/gt_[A-Za-z0-9_-]+/, html)
    assert Accounts.ingest_stamp(token) == {:ok, %{}}
    refute Accounts.teams?()
  end

  test "an admin makes a token, sees it once and revokes it", %{conn: conn} do
    team = team_fixture("platform")
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, lv, _html} = live(conn, ~p"/admin/rollout")

    html =
      lv |> form("#token-form", token: %{team_id: team.id, name: "laptops"}) |> render_submit()

    [token] = Regex.run(~r/gt_[A-Za-z0-9_-]+/, html)
    assert Accounts.ingest_stamp(token) == {:ok, %{"team.name" => "platform"}}

    [record] = Accounts.list_ingest_tokens()
    lv |> element("#token-#{record.id} button", "Revoke") |> render_click()
    refute has_element?(lv, "#new-token")
    assert Accounts.ingest_stamp(token) == :error
  end

  test "the rollout has the hooks of the setup page and the token that the admin made last",
       %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, setup, _html} = live(conn, ~p"/setup/more")
    {:ok, lv, _html} = live(conn, ~p"/admin/rollout")

    managed = snippet_json(lv, "#claude-managed")
    assert snippet_json(lv, "#claude-console") == %{"env" => managed["env"]}
    assert has_element?(lv, "#codex-console", "Bearer <org or team token>")
    assert managed["env"]["OTEL_LOG_TOOL_DETAILS"] == "1"

    assert managed["env"]["OTEL_EXPORTER_OTLP_HEADERS"] ==
             "Authorization=Bearer <org or team token>"

    assert Map.keys(managed["hooks"]) ==
             Map.keys(snippet_json(setup, "#claude-hooks pre")["hooks"])

    html = lv |> form("#token-form", token: %{name: "laptops"}) |> render_submit()
    [token] = Regex.run(~r/gt_[A-Za-z0-9_-]+/, html)
    managed = snippet_json(lv, "#claude-managed")
    assert managed["env"]["OTEL_EXPORTER_OTLP_HEADERS"] == "Authorization=Bearer #{token}"

    assert snippet_json(lv, "#claude-console") == %{"env" => managed["env"]}

    codex = snippet_text(lv, "#codex-console")
    assert String.starts_with?(codex, "[otel]")
    assert codex =~ ~s(trace_exporter = "none")
    assert codex =~ "log_user_prompt = false"
    refute codex =~ "geared hook"

    for signal <- ~w(logs metrics) do
      assert codex =~
               ~s(endpoint = "#{managed["env"]["OTEL_EXPORTER_OTLP_ENDPOINT"]}/v1/#{signal}", protocol = "binary", headers = { "Authorization" = "Bearer #{token}" })
    end

    hooks = snippet_json(lv, "#codex-managed")
    assert hooks == snippet_json(setup, "#codex-hooks pre")

    for entries <- [managed["hooks"], hooks["hooks"]] do
      refute JSON.encode!(entries) =~ token
      refute JSON.encode!(entries) =~ "--token"
    end
  end

  test "the token of a removed person keeps its kind, not the org label", %{conn: conn} do
    ana = user_fixture(email: "ana@example.com")
    {:ok, _token, ana_token} = Accounts.create_ingest_token(ana, %{name: "work laptop"})
    {:ok, _token, org_token} = Accounts.create_ingest_token(nil, %{name: "laptops"})
    {:ok, _} = Accounts.delete_user(ana)

    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, lv, _html} = live(conn, ~p"/admin/rollout")

    assert has_element?(lv, "#token-#{ana_token.id}", "Removed person")
    refute has_element?(lv, "#token-#{ana_token.id}", "Whole org")
    assert has_element?(lv, "#token-#{org_token.id}", "Whole org")
  end

  test "the guide verifies only the selected agent and new token", %{conn: conn} do
    {:ok, other, _} = Accounts.create_ingest_token(nil, %{name: "Existing"})
    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/admin/rollout")
    view |> form("#token-form", token: %{agents: "claude_code"}) |> render_submit()

    assert has_element?(
             view,
             "#claude-guide a[href='https://claude.ai/admin-settings/claude-code']"
           )

    refute has_element?(view, "#codex-guide")
    refute has_element?(view, "#verify-codex")

    "Authorization=Bearer " <> token =
      snippet_json(view, "#claude-console")["env"]["OTEL_EXPORTER_OTLP_HEADERS"]

    send_data = fn token, path, body ->
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer " <> token)
      |> post(path, JSON.encode!(body))
      |> response(200)
    end

    send_data.(other, "/v1/logs", Geared.Fixtures.request_log("old"))
    send_data.(token, "/v1/logs", %{"resourceLogs" => []})
    assert has_element?(view, "#verify-claude_code-logs", "Waiting")
    send_data.(token, "/v1/logs", Geared.Fixtures.request_log("new"))
    assert has_element?(view, "#verify-claude_code-logs", "Logs received")
    assert has_element?(view, "#verify-claude_code-metrics", "Waiting")

    metrics =
      File.read!("test/support/fixtures/claude_interactive_metrics.json") |> JSON.decode!()

    send_data.(token, "/v1/metrics", metrics)
    assert has_element?(view, "#verify-claude_code-metrics", "Metrics received")
    view |> element("#finish-rollout") |> render_click()
    refute has_element?(view, "#verify-rollout")
    refute has_element?(view, "pre", token)
    assert Accounts.ingest_stamp(token) == {:ok, %{}}

    view |> form("#token-form", token: %{agents: "codex"}) |> render_submit()
    refute has_element?(view, "#claude-guide")
    assert has_element?(view, "#codex-guide a[href='https://admin.openai.com/']")
    [new_token] = Regex.run(~r/gt_[A-Za-z0-9_-]+/, snippet_text(view, "#codex-console"))

    codex =
      Geared.Fixtures.request_log("codex")
      |> JSON.encode!()
      |> String.replace("claude_code.api_request", "codex.sse_event")
      |> JSON.decode!()

    send_data.(token, "/v1/logs", codex)
    assert has_element?(view, "#verify-codex-logs", "Waiting")
    send_data.(new_token, "/v1/logs", codex)
    assert has_element?(view, "#verify-codex-logs", "Logs received")
  end

  defp snippet_json(lv, selector), do: JSON.decode!(snippet_text(lv, selector))

  defp snippet_text(lv, selector) do
    lv
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
  end
end
