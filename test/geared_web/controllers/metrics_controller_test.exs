defmodule GearedWeb.MetricsControllerTest do
  use GearedWeb.ConnCase, async: false

  test "metrics need a dedicated bearer credential and exclude personal data", %{conn: conn} do
    previous = Application.fetch_env(:geared, :metrics_token)

    on_exit(fn ->
      case previous do
        :error -> Application.delete_env(:geared, :metrics_token)
        {:ok, t} -> Application.put_env(:geared, :metrics_token, t)
      end
    end)

    Application.delete_env(:geared, :metrics_token)
    assert response(get(conn, "/metrics"), 404) == ""
    token = Base.url_encode64(:crypto.strong_rand_bytes(32))
    Application.put_env(:geared, :metrics_token, token)
    assert response(get(conn, "/metrics"), 401) == ""

    assert conn
           |> put_req_header("authorization", "Bearer wrong")
           |> get("/metrics")
           |> response(401) == ""

    Geared.Operations.History.track("github", fn -> {:error, "private@example.org"} end)
    {:ok, _, _} = Geared.Accounts.create_ingest_token(nil, %{name: "private"})
    assert response(post(conn, "/v1/hooks", %{}), 401)

    body =
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> get("/metrics")
      |> response(200)

    assert body =~ "geared_ready 1"
    assert body =~ ~r/geared_ingest_requests_total\{status="4xx"\} [1-9]/
    assert body =~ ~s(geared_maintenance_failed{task="github"} 1)
    refute body =~ token
    refute body =~ "private"
  end
end
