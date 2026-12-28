defmodule GearedWeb.AnalyticsControllerTest do
  use GearedWeb.ConnCase, async: false

  @path "/api/v1/analytics/totals"

  if Application.compile_env(:geared, :cloud) do
    test "Cloud has no instance totals endpoint" do
      assert :error == Phoenix.Router.route_info(GearedWeb.Router, "GET", @path, "localhost")
    end
  else
    import Geared.Fixtures

    @key "GEARED_ANALYTICS_TOKEN"
    @period %{"from" => "2026-11-24", "to" => "2026-11-26"}

    setup do
      previous = System.get_env(@key)

      on_exit(fn ->
        if previous, do: System.put_env(@key, previous), else: System.delete_env(@key)
      end)

      token = Base.encode16(:crypto.strong_rand_bytes(32))
      System.put_env(@key, token)
      %{token: token}
    end

    test "disabled or invalid credentials do not expose data", %{conn: conn, token: token} do
      assert json_response(get(conn, @path, %{}), 401) == %{"error" => "unauthorized"}
      assert json_response(get(conn, @path, Map.put(@period, "token", token)), 401)

      duplicate = %{
        conn
        | req_headers: [
            {"authorization", "Bearer " <> token},
            {"authorization", "Bearer wrong"} | conn.req_headers
          ]
      }

      assert json_response(get(duplicate, @path, @period), 401)
      {:ok, ingest, _} = Geared.Accounts.create_ingest_token(nil, %{name: "BI test"})
      assert json_response(get(bearer(conn, ingest), @path, @period), 401)

      for invalid <- ["short", String.duplicate(" ", 40), ingest] do
        System.put_env(@key, invalid)
        assert json_response(get(bearer(conn, invalid), @path, @period), 404)
      end

      System.delete_env(@key)
      assert json_response(get(bearer(conn, token), @path, @period), 404)
    end

    test "rejects malformed, empty or excessive periods and personal filters", %{
      conn: conn,
      token: token
    } do
      for params <- [
            %{},
            %{@period | "to" => "2026-11-24"},
            %{@period | "to" => "2026-11-23"},
            %{@period | "to" => "2026-11-31"},
            %{@period | "to" => "2027-11-26"},
            %{@period | "from" => ["2026-11-24"]},
            Map.put(@period, "person", "someone@example.org")
          ] do
        assert json_response(get(bearer(conn, token), @path, params), 400) == %{
                 "error" => "invalid_period"
               }
      end
    end

    test "a leap year fits in one read-only request", %{conn: conn, token: token} do
      Geared.Repo.query!("SET TRANSACTION READ ONLY")
      period = %{"from" => "2024-01-01", "to" => "2025-01-01"}

      assert json_response(get(bearer(conn, token), @path, period), 200)["totals"]["sessions"] ==
               0
    end

    test "returns only instance totals for the requested UTC dates", %{conn: conn, token: token} do
      for name <- ~w(claude_metrics codex_metrics),
          do: Geared.Ingest.ingest("metrics", otlp(name))

      for name <- ~w(claude_logs codex_logs), do: Geared.Ingest.ingest("logs", otlp(name))

      response = get(bearer(conn, token), @path, @period)
      assert get_resp_header(response, "cache-control") == ["no-store"]
      data = json_response(response, 200)
      totals = data["totals"]
      assert data == Map.put(@period, "totals", totals)

      assert Enum.sort(Map.keys(totals)) ==
               ~w(agent_hours commits deliveries human_hours sessions spend_usd tokens)

      assert Enum.all?(Map.values(totals), &is_number/1)
      assert totals["sessions"] == 2
      assert_in_delta totals["spend_usd"], 0.0570568, 0.00001
      assert totals["tokens"] > 42_165

      earlier = %{"from" => "2026-11-23", "to" => "2026-11-24"}

      assert json_response(get(bearer(conn, token), @path, earlier), 200)["totals"]["sessions"] ==
               0
    end

    test "counts interactive agent time across people", %{conn: conn, token: token} do
      for team <- ["platform", "infra"], do: week_of_work(team, 0, 0, ~U[2026-11-24 00:00:00Z])

      totals = json_response(get(bearer(conn, token), @path, @period), 200)["totals"]
      assert_in_delta totals["agent_hours"], 0.5, 0.0001
      assert_in_delta totals["human_hours"], 10 / 60, 0.0001
    end

    defp bearer(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)
  end
end
