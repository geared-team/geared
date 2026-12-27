defmodule GearedWeb.ProbeControllerTest do
  use GearedWeb.ConnCase, async: true

  alias Geared.Repo

  test "readiness allows a backfill but requires every migration", %{conn: conn} do
    Repo.query!("UPDATE rollup_state SET backfill_before = now()")
    assert text_response(get(conn, "/readyz"), 200) == "ok"

    Repo.query!(
      "DELETE FROM schema_migrations WHERE version = (SELECT min(version) FROM schema_migrations)"
    )

    assert text_response(get(conn, "/readyz"), 503) == "not ready"
  end

  test "only liveness succeeds without a database pool", %{conn: conn} do
    Repo.put_dynamic_repo(:offline)
    assert text_response(get(conn, "/healthz"), 200) == "ok"
    assert text_response(get(conn, "/readyz"), 503) == "not ready"
  end
end
