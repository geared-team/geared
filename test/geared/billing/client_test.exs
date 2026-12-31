defmodule Geared.Billing.ClientTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  alias Geared.Billing.Client

  @day ~D[2026-01-01]
  @key "synthetic-secret"

  @credentials %{"token" => @key, "workspace_id" => "ws_123"}
  test "ChatGPT keeps workspace units and date bounds across pages" do
    plug = fn conn ->
      assert conn.method == "GET"
      assert conn.host == "api.chatgpt.com"
      assert conn.request_path == "/v1/analytics/workspaces/ws_123/usage"
      assert get_req_header(conn, "authorization") == ["Bearer " <> @key]
      assert %{"start_time" => "1767225600", "end_time" => "1767398400"} = conn.query_params

      case conn.query_params["page"] do
        nil ->
          Req.Test.json(conn, %{
            data: [usage(1_767_225_600, %{credits: "1.125"})],
            has_more: true,
            next_page: "a+b&c"
          })

        "a+b&c" ->
          Req.Test.json(conn, %{
            data: [usage(1_767_312_000, %{cost_usd: "0.0123456789"})],
            has_more: false
          })
      end
    end

    assert {:ok, [first, last]} =
             Client.fetch(:chatgpt, @credentials, @day, ~D[2026-01-02], plug: plug)

    assert first.unit == :credits and first.amount == Decimal.new("1.125")
    assert last.unit == :usd and last.amount == Decimal.new("0.0123456789")
  end

  defp usage(start, totals),
    do: %{
      object: "workspace.usage.result",
      start_time: start,
      end_time: start + 86400,
      totals: totals
    }

  test "missing or ambiguous units cannot produce a workspace total" do
    for totals <- [%{}, %{credits: 1, cost_usd: 2}, %{credits: "NaN"}] do
      plug = fn conn ->
        Req.Test.json(conn, %{data: [usage(1_767_225_600, totals)], has_more: false})
      end

      assert {:error, :invalid_response} =
               Client.fetch(:chatgpt, @credentials, @day, @day, plug: plug)
    end
  end

  test "Anthropic splits at 31 days and converts discounted fractional cents to USD" do
    plug = fn conn ->
      assert conn.method == "GET"
      assert conn.scheme == :https
      assert conn.host == "api.anthropic.com"
      assert conn.request_path == "/v1/organizations/analytics/cost"
      assert get_req_header(conn, "x-api-key") == [@key]
      assert get_req_header(conn, "anthropic-beta") == ["analytics-usage-cost-2026-08-24"]

      assert %{
               "products" => ["claude_code"],
               "time_bucket_width" => "1d",
               "group_by" => ["cost_type"]
             } = conn.query_params

      case conn.query_params do
        %{"starting_at" => "2026-01-01T00:00:00Z", "ending_at" => "2026-02-01T00:00:00Z"} ->
          Req.Test.json(conn, %{data: [anthropic("123.456789")], has_more: false})

        %{"starting_at" => "2026-02-01T00:00:00Z", "ending_at" => "2026-02-02T00:00:00Z"} ->
          send(self(), :second_window)
          Req.Test.json(conn, %{data: [], has_more: false})
      end
    end

    assert {:ok, [row]} = Client.fetch(:claude, @key, @day, ~D[2026-02-01], plug: plug)
    assert_received :second_window
    assert row == %{date: @day, unit: :usd, category: "tokens", amount: Decimal.new("1.23456789")}
  end

  test "a later failure or repeated cursor discards earlier rows" do
    for {status, reason} <- [
          {200, :invalid_response},
          {401, :unauthorized},
          {403, :unauthorized},
          {429, :rate_limited},
          {503, :request_failed}
        ] do
      plug = fn conn ->
        status = if conn.query_params["page"], do: status, else: 200
        page = %{data: [anthropic("100")], has_more: true, next_page: "same"}
        send_resp(conn, status, if(status == 200, do: JSON.encode!(page), else: @key))
      end

      assert {:error, ^reason} = Client.fetch(:claude, @key, @day, @day, plug: plug)
    end
  end

  test "redirects cannot forward credentials and provider errors do not log keys" do
    plug = fn conn ->
      assert conn.host == "api.anthropic.com"
      conn |> put_resp_header("location", "https://other.invalid/") |> send_resp(307, @key)
    end

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, :request_failed} =
                 Client.fetch(:claude, @key, @day, @day,
                   plug: plug,
                   redirect: true,
                   url: "https://other.invalid"
                 )
      end)

    refute log =~ @key
  end

  test "empty reports differ from missing, malformed, foreign or out-of-range costs" do
    empty = fn conn -> Req.Test.json(conn, %{data: [], has_more: false}) end
    assert {:ok, []} = Client.fetch(:claude, @key, @day, @day, plug: empty)

    for item <- [
          anthropic(nil),
          anthropic("NaN"),
          anthropic("1 USD"),
          put_in(anthropic("2"), [:cost, :currency], "EUR"),
          %{anthropic("1") | starting_at: "2026-01-02T00:00:00Z"}
        ] do
      plug = fn conn -> Req.Test.json(conn, %{data: [item], has_more: false}) end
      assert {:error, :invalid_response} = Client.fetch(:claude, @key, @day, @day, plug: plug)
    end
  end

  test "transport failures and incomplete responses never become empty reports" do
    timeout = fn conn -> Req.Test.transport_error(conn, :timeout) end

    assert {:error, :request_failed} =
             Client.fetch(:chatgpt, @credentials, @day, @day, plug: timeout)

    for body <- ["", "{}", ~s({"data":[],"has_more":true}), ~s({"data":[],"has_more":false}x)] do
      plug = fn conn -> send_resp(conn, 200, body) end

      assert {:error, :invalid_response} =
               Client.fetch(:chatgpt, @credentials, @day, @day, plug: plug)
    end
  end

  test "invalid input cannot send a request" do
    opts = [plug: fn _ -> flunk("unexpected request") end]

    assert {:error, :invalid_key} =
             Client.fetch(:chatgpt, "sk-ant-admin01-synthetic", @day, @day, opts)

    assert {:error, :invalid_key} =
             Client.fetch(:claude, "sk-admin-synthetic", @day, @day, opts)

    assert {:error, :invalid_workspace} =
             Client.fetch(
               :chatgpt,
               %{@credentials | "workspace_id" => "../other"},
               @day,
               @day,
               opts
             )

    assert {:error, :missing_key} = Client.fetch(:chatgpt, nil, @day, @day, opts)
    assert {:error, :invalid_key} = Client.fetch(:chatgpt, "key\r\nheader", @day, @day, opts)
    assert {:error, :unsupported_provider} = Client.fetch(:other, @key, @day, @day, opts)
    assert {:error, :invalid_range} = Client.fetch(:chatgpt, @key, @day, ~D[2025-12-31], opts)
  end

  defp anthropic(amount) do
    %{
      starting_at: "2026-01-01T00:00:00Z",
      group: %{cost_type: "tokens"},
      cost: %{amount: amount, list_amount: "200.000000", currency: "USD"}
    }
  end
end
