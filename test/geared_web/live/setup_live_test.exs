defmodule GearedWeb.SetupLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.Repo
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

    lv |> form("#team-form", %{"team" => "", "token" => "gt_abc"}) |> render_change()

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

  test "the first token from the setup page is in the command, and data without it is refused",
       %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")
    assert has_element?(lv, "#waiting")

    lv |> form("#token-form", %{"new_token" => %{"team" => "platform"}}) |> render_submit()
    [_, token] = Regex.run(~r/Bearer (gt_[A-Za-z0-9_-]+)/, render(element(lv, "#claude-session")))

    assert post_logs(nil).status == 401
    assert post_logs(token).status == 200
    assert [%{attributes: %{"team.name" => "platform"}}] = Repo.all(Event)

    send(lv.pid, {:ingested, "otel"})
    assert has_element?(lv, "#received")
  end

  test "a team name that is not valid shows why and makes no token", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")
    lv |> form("#token-form", %{"new_token" => %{"team" => "Platform Team"}}) |> render_submit()

    assert has_element?(lv, "#token-form", "use letters, digits")
    refute Geared.Accounts.ingest_tokens?()
  end

  test "only an admin can make a token", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(%{role: "member", teams: ["platform"]}))
    {:ok, lv, _html} = live(conn, ~p"/setup")
    refute has_element?(lv, "#token-form")

    render_submit(lv, "make_token", %{"new_token" => %{"team" => "platform"}})
    refute Geared.Accounts.ingest_tokens?()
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
