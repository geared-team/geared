defmodule GearedWeb.SetupLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "puts the ingest token into every agent configuration", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/setup")
    refute has_element?(lv, "#claude-session", "Authorization")

    lv |> form("#team-form", %{"team" => "", "token" => "gt_abc"}) |> render_change()

    assert has_element?(
             lv,
             "#claude-session",
             ~s(OTEL_EXPORTER_OTLP_HEADERS="Authorization=Bearer gt_abc")
           )

    assert has_element?(lv, "#claude-settings", "--token gt_abc")
    assert has_element?(lv, "#codex-config", ~s(headers = { "Authorization" = "Bearer gt_abc" }))
    assert has_element?(lv, "#gemini", "otlpHeaders")
    assert has_element?(lv, "#cursor", "--token gt_abc")
  end
end
