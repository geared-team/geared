defmodule GearedWeb.PublicOriginTest do
  use GearedWeb.ConnCase, async: false

  setup do
    previous = Application.fetch_env(:geared, :public_origin)

    on_exit(fn ->
      case previous do
        :error -> Application.delete_env(:geared, :public_origin)
        {:ok, config} -> Application.put_env(:geared, :public_origin, config)
      end
    end)

    Application.put_env(:geared, :public_origin, https: true, ingest_host: "ingest.example.org")
    :ok
  end

  test "a separate ingestion host only serves telemetry posts" do
    for path <- ~w(/ /users/log-in /install.sh /v1/hooks /favicon.svg) do
      assert get(build_conn(), "http://ingest.example.org" <> path).status == 404
    end

    Geared.Accounts.create_ingest_token(nil, %{name: "agent"})
    conn = post(build_conn(), "http://ingest.example.org/v1/logs", %{})
    assert conn.status == 401
    assert post(build_conn(), "http://ingest.example.org/users/log-in", %{}).status == 404
  end

  test "an HTTPS proxy protects login cookies on its HTTP upstream" do
    Geared.AccountsFixtures.user_fixture()
    conn = get(build_conn(), "http://app.example.org/users/log-in")
    assert conn.status == 200
    assert get_resp_header(conn, "strict-transport-security") == ["max-age=31536000"]
    assert conn.resp_cookies["_geared_key"].secure
  end
end
