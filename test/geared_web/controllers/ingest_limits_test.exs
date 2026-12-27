defmodule GearedWeb.IngestLimitsTest do
  use GearedWeb.ConnCase, async: true

  alias Geared.Accounts
  alias GearedWeb.IngestAuth

  test "invalid credentials take precedence over malformed JSON", %{conn: conn} do
    {:ok, _, _} = Accounts.create_ingest_token(nil, %{name: "test"})
    conn = put_req_header(conn, "content-type", "application/json")

    for path <- ["/v1/hooks", "/%761/hooks"] do
      assert post(conn, path, "invalid").status == 401
    end
  end

  test "a token over its quota does not block another token" do
    request = fn ->
      {:ok, token, _} = Accounts.create_ingest_token(nil, %{name: "agent"})
      build_conn() |> put_req_header("authorization", "Bearer " <> token)
    end

    first = request.()
    refute IngestAuth.call(first, limit: 1).halted
    blocked = IngestAuth.call(first, limit: 1)
    assert blocked.status == 429
    assert [seconds] = get_resp_header(blocked, "retry-after")
    assert String.to_integer(seconds) in 1..60
    refute IngestAuth.call(request.(), limit: 1).halted
  end
end
