defmodule GearedWeb.SetupIngestUrlTest do
  # Not async: the test changes application config.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  test "the agent commands use GEARED_INGEST_URL when it is set", %{conn: conn} do
    Application.put_env(:geared, :ingest_url, "https://ingest.example.com")
    on_exit(fn -> Application.delete_env(:geared, :ingest_url) end)

    {:ok, lv, _html} = live(conn, ~p"/setup")

    assert has_element?(
             lv,
             "#claude-session",
             "OTEL_EXPORTER_OTLP_ENDPOINT=https://ingest.example.com"
           )

    {:ok, admin, _html} =
      live(
        log_in_user(build_conn(), Geared.AccountsFixtures.user_fixture(role: "admin")),
        ~p"/admin/rollout"
      )

    assert has_element?(
             admin,
             "#claude-managed",
             ~s("OTEL_EXPORTER_OTLP_ENDPOINT": "https://ingest.example.com")
           )

    assert has_element?(admin, "#cursor-export", "https://ingest.example.com")
    actor = Geared.Repo.one!(Geared.Accounts.User)

    assert {:ok, row} =
             Geared.Instance.save(actor, %{"ingest_url" => "https://other.example.com"})

    assert is_nil(row.ingest_url)
  end

  test "the agent commands use 127.0.0.1 when the browser opened localhost" do
    {:ok, lv, _html} = live(get(build_conn(), "http://localhost:4020/setup"))

    assert has_element?(
             lv,
             "#claude-session",
             "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4020"
           )
  end
end
