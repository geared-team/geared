defmodule Geared.Activity.PricesTest do
  # The tests change the price list of the application and run the rollup
  # job, which holds the rollup lock until the end of the test transaction.
  use Geared.DataCase, async: false

  alias Geared.{Analytics, Ingest, Repo, Rollups}

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}

  # A Codex request of `model` at `at` through OpenTelemetry: 1M input
  # tokens and 100k output tokens.
  defp codex_request(session, model, at, extra \\ []) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "codex.sse_event"},
                  "attributes" =>
                    Enum.map(
                      [
                        "conversation.id": session,
                        "user.email": "ana@acme.dev",
                        "event.kind": "response.completed",
                        model: model,
                        input_token_count: 1_000_000,
                        output_token_count: 100_000
                      ] ++ extra,
                      fn {k, v} -> attr(k, v) end
                    )
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp put_prices(extra) do
    prices = Application.get_env(:geared, :model_prices)
    on_exit(fn -> Application.put_env(:geared, :model_prices, prices) end)
    Application.put_env(:geared, :model_prices, Map.merge(prices, extra))
  end

  # The stored rows of the session, not the raw rows of a page edge.
  defp stored(session) do
    %{rows: [[cost, estimated]]} =
      Repo.query!(
        "SELECT sum(cost), sum(estimated_cost) FROM session_hours WHERE session_id = $1",
        [session]
      )

    %{rows: [[model_estimated]]} =
      Repo.query!(
        "SELECT sum(estimated_cost) FROM session_hour_models WHERE session_id = $1",
        [session]
      )

    %{cost: cost, estimated: estimated, model_estimated: model_estimated}
  end

  test "Codex estimates use the published rates for each token type" do
    tokens = %{
      "input_tokens" => 100_000,
      "cache_read_tokens" => 50_000,
      "cache_creation_tokens" => 20_000,
      "output_tokens" => 10_000
    }

    assert Geared.Activity.Prices.split("gpt-6.3-astra", tokens) == %{
             "input" => 0.8,
             "cache_read" => 0.02,
             "cache_write" => 0.2,
             "output" => 0.4
           }

    assert Geared.Activity.Prices.estimate("codex-auto-review", tokens) == nil
  end

  test "Fast mode uses the entire prompt, including cache hits, to select the context rate" do
    at = ~U[2026-12-01 00:00:00Z]

    for {id, count} <- [{"short", 272_000}, {"long", 272_001}] do
      codex_request(id, "gpt-6.3-astra", at,
        input_token_count: count,
        cached_token_count: 200_000,
        cache_write_token_count: 20_000,
        service_tier: "priority"
      )
    end

    Rollups.run()

    for {id, cost} <- [{"short", 9.392}, {"long", 14.784032}] do
      assert_in_delta stored(id).cost, cost, 1.0e-8
      assert_in_delta Analytics.Sessions.session(id, %{teams: :all}).cost, cost, 1.0e-8
    end
  end

  test "Ultrafast rates change at midnight Pacific" do
    for {at, expected} <- [{~U[2027-03-01 07:59:59Z], 6}, {~U[2027-03-01 08:00:00Z], 12}] do
      assert Geared.Activity.Prices.estimate(
               "gpt-6.2-sol",
               %{"speed" => "ultrafast", "output_tokens" => 200_000},
               at
             ) == expected
    end
  end

  test "Claude mixed cache writes replace part of the default price, including in Fast mode" do
    data =
      Geared.Ingest.Normalize.event(%{
        name: "claude_code.api_request",
        attributes: %{
          "model" => "claude-opus-5-5",
          "speed" => "fast",
          "cache_creation_tokens" => 100_000,
          "cache_creation_5m_tokens" => 40_000,
          "cache_creation_1h_tokens" => 60_000,
          "cost_usd" => 0,
          "output_tokens" => 1_000
        }
      }).data

    at = ~U[2026-12-01 00:00:00.000000Z]

    Geared.Activity.insert(Geared.Activity.Event, [
      %{
        source: "otel",
        source_key: "cache",
        agent: "claude_code",
        name: "claude_code.api_request",
        kind: "request",
        session_id: "cache",
        time: at,
        data: data,
        attributes: %{}
      }
    ])

    Rollups.run()
    assert_in_delta stored("cache").cost, 1.4, 1.0e-8
    assert_in_delta Geared.Activity.Prices.estimate(data["model"], data, at), 1.4, 1.0e-8
  end

  test "Codex sign-in mode takes precedence over the account ID" do
    at = ~U[2026-12-01 00:00:00Z]
    codex_request("chat", "codex-auto-review", at, auth_mode: "Chatgpt")
    codex_request("api", "codex-auto-review", at, auth_mode: "ApiKey", "user.account_id": "acct")
    Rollups.run()
    assert stored("chat").cost == 0.0
    assert is_nil(stored("api").cost)

    put_prices(%{"codex-auto-review" => {2.0, 0.2, 10.0}})
    assert %{cost: +0.0, estimated: 0} = Analytics.Sessions.session("chat", %{teams: :all})
    assert %{cost: 3.0, estimated: 1} = Analytics.Sessions.session("api", %{teams: :all})
  end

  test "only ChatGPT auto-reviews from the announcement date are included" do
    at = ~U[2026-10-06 00:00:00.000000Z]
    data = %{"model" => "codex-auto-review", "input_tokens" => 100}
    account = %{"user.account_id" => "acct"}

    events =
      for {id, time, attrs, usage} <- [
            {"included", at, account, Map.put(data, "cost_usd", 0.0)},
            {"early", DateTime.add(at, -1), account, data},
            {"missing", at, %{}, data},
            {"blank", at, %{"user.account_id" => " "}, data},
            {"reported", at, account, Map.put(data, "cost_usd", 0.25)}
          ] do
        %{
          source: "otel",
          source_key: id,
          agent: "codex",
          name: "codex.sse_event",
          kind: "request",
          session_id: id,
          time: time,
          data: usage,
          attributes: attrs
        }
      end

    Geared.Activity.insert(Geared.Activity.Event, events)
    Rollups.run()
    assert stored("included").cost == 0.0
    assert Analytics.Sessions.session("included", %{teams: :all}).cost == 0.0
    assert stored("reported").cost == 0.25
    for id <- ~w(early missing blank), do: assert(is_nil(stored(id).cost))

    filters = %{teams: :all, since: at, until: DateTime.add(at, 1)}
    assert %{checked: 4, missing: ["codex-auto-review"]} = Analytics.Readiness.pricing(filters)

    assert %{checked: 2, missing: []} =
             Analytics.Readiness.pricing(Map.put(filters, :person, "acct"))
  end

  test "a reported zero with usage needs a price, including in previously paid hours" do
    at = DateTime.utc_now() |> Rollups.floor_hour() |> DateTime.add(-2, :hour)
    put_prices(%{"listed" => {2.0, 0.2, 10.0, 4.0}})

    events =
      for {id, model, cost, tokens} <- [
            {"mixed", "listed", 0.0, %{"cache_creation_tokens" => 500_000}},
            {"mixed", "listed", 3.0, %{"input_tokens" => 100}},
            {"unknown", "missing", 0, %{"output_tokens" => 1}},
            {"empty", "missing", 0, %{}}
          ] do
        %{
          source: "otel",
          source_key: "#{id}-#{cost}",
          agent: "claude_code",
          name: "claude_code.api_request",
          kind: "request",
          session_id: id,
          time: at,
          data: Map.merge(tokens, %{"model" => model, "cost_usd" => cost}),
          attributes: %{}
        }
      end

    Geared.Activity.insert(Geared.Activity.Event, events)
    filters = %{teams: :all, since: at, until: DateTime.add(at, 1, :hour)}
    assert %{cost: 5.0, estimated: 1} = Analytics.Sessions.session("mixed", filters)
    assert is_nil(Analytics.Sessions.session("unknown", filters).cost)
    assert %{missing: ["missing"]} = Analytics.Readiness.pricing(filters)
    Rollups.run()
    assert stored("empty").cost == 0.0
    assert is_nil(stored("unknown").cost)

    # Version 2 counted both requests as priced and kept only the positive charge.
    Repo.query!("UPDATE rollup_state SET version = 2")

    Repo.query!(
      "UPDATE session_hours SET cost = 3, estimated_cost = NULL WHERE session_id = 'mixed'"
    )

    assert Rollups.upgrade()
    assert Rollups.run() == 3
    refute Rollups.upgrade()
    assert %{cost: 5.0, estimated: 2.0, model_estimated: 2.0} = stored("mixed")
    assert %{"cache_write" => 2.0, "input" => 3.0} = Analytics.cost_by_type(filters)

    row = %{sessions: ["mixed", "unknown"], pr_counts: %{"mixed" => 2, "unknown" => 1}}
    assert %{sessions: [%{cost: 2.5}, %{cost: nil}]} = Analytics.Outcomes.cost_breakdown(row)
  end

  test "repricing preserves hours without raw events after a retention increase" do
    now = DateTime.utc_now()
    put_prices(%{"retained" => {1.0, 0.1, 10.0}})
    codex_request("history", "retained", DateTime.add(now, -60, :day))
    codex_request("history", "retained", DateTime.add(now, -1, :day))
    Rollups.run()
    assert_in_delta stored("history").cost, 4.0, 1.0e-8
    Geared.Retention.delete_before(DateTime.add(now, -32, :day))
    put_prices(%{"retained" => {3.0, 0.1, 10.0}})
    assert Rollups.reprice() == 1
    Rollups.run()
    assert_in_delta stored("history").cost, 6.0, 1.0e-8
  end

  test "a Codex request with no price at ingest gets a cost after the price is added" do
    codex_request("x1", "gpt-later", DateTime.add(DateTime.utc_now(), -2 * 3600))
    Rollups.run()
    Rollups.reprice()

    assert %{cost: nil, estimated: nil} = stored("x1")

    # $2 and $10 per million input and output tokens: $2 + $1.
    put_prices(%{"gpt-later" => {2.0, 0.2, 10.0}})
    assert Rollups.reprice() == 1
    assert Rollups.run() == 1

    assert %{cost: cost, estimated: estimated, model_estimated: model_estimated} = stored("x1")
    assert_in_delta cost, 3.0, 1.0e-9
    assert_in_delta estimated, 3.0, 1.0e-9
    assert_in_delta model_estimated, 3.0, 1.0e-9

    # The fingerprint of the build is stored, so the next run does nothing.
    assert Rollups.reprice() == 0
  end

  test "an estimate that an older release stored is priced again, and a corrected price reprices it" do
    Geared.Activity.insert(Geared.Activity.Event, [
      %{
        source: "otel",
        source_key: "codex-legacy",
        agent: "codex",
        name: "codex.sse_event",
        kind: "request",
        session_id: "legacy",
        time: DateTime.add(DateTime.utc_now(), -2 * 3600),
        data: %{
          "model" => "gpt-fixed",
          "input_tokens" => 1_000_000,
          "cost_usd" => 9.99,
          "cost_estimated" => true
        },
        attributes: %{}
      }
    ])

    put_prices(%{"gpt-fixed" => {2.0, 0.2, 10.0}})
    Rollups.run()
    Rollups.reprice()

    assert %{cost: cost, estimated: estimated} = stored("legacy")
    assert_in_delta cost, 2.0, 1.0e-9
    assert_in_delta estimated, 2.0, 1.0e-9

    put_prices(%{"gpt-fixed" => {3.0, 0.3, 15.0}})
    assert Rollups.reprice() == 1
    assert Rollups.run() == 1
    assert_in_delta stored("legacy").cost, 3.0, 1.0e-9
  end

  test "a price with an effective date applies only to usage after that date" do
    from = Date.add(Date.utc_today(), -2)
    midnight = DateTime.new!(from, ~T[00:00:00])

    put_prices(%{"gpt-dated" => [{nil, {1.0, 0.1, 10.0}}, {from, {2.0, 0.2, 20.0}}]})

    codex_request("before", "gpt-dated", DateTime.add(midnight, -3600))
    codex_request("after", "gpt-dated", DateTime.add(midnight, 3600))
    Rollups.run()

    # Before: $1 + $1. After: $2 + $2.
    assert_in_delta stored("before").cost, 2.0, 1.0e-9
    assert_in_delta stored("after").cost, 4.0, 1.0e-9

    # The session page and the raw rows of a window inside one hour use the
    # same rule.
    assert_in_delta Analytics.Sessions.session("before", %{teams: :all}).cost, 2.0, 1.0e-9
    assert_in_delta Analytics.Sessions.session("after", %{teams: :all}).cost, 4.0, 1.0e-9

    for {at, cost} <- [{-3600, 2.0}, {3600, 4.0}] do
      t = DateTime.add(midnight, at)
      filters = %{since: DateTime.add(t, -1800), until: DateTime.add(t, 1800), teams: :all}
      assert Rollups.split(filters) |> then(fn {h1, h2} -> h1 == h2 end)
      assert_in_delta Analytics.headline(filters).cost, cost, 1.0e-9
    end

    tokens = %{"input_tokens" => 1_000_000, "output_tokens" => 100_000}
    assert Geared.Activity.Prices.estimate("gpt-dated", tokens, Date.add(from, -1)) == 2.0
    assert Geared.Activity.Prices.estimate("gpt-dated", tokens, from) == 4.0

    # An estimate without a date uses the current price.
    assert_in_delta Geared.Activity.Prices.estimate("gpt-dated", %{"input_tokens" => 1_000_000}),
                    2.0,
                    1.0e-9
  end

  test "the coverage counts a Cursor session without a cost, also with all tokens priced" do
    codex_request("x1", "gpt-5.6-terra", DateTime.add(DateTime.utc_now(), -3600))

    # Cursor sends hooks, but no tokens and no cost.
    Ingest.hook(%{"conversation_id" => "k1", "hook_event_name" => "stop"}, %{
      "x-geared-agent" => "cursor"
    })

    now = DateTime.utc_now()
    priced = Analytics.priced(%{since: DateTime.add(now, -86_400), until: now, teams: :all})

    assert priced.share == 1.0
    assert priced.sessions == 2
    assert priced.session_share == 0.5

    html =
      Phoenix.LiveViewTest.rendered_to_string(
        GearedWeb.CostViz.priced(%{id: "p", priced: priced, class: nil})
      )

    assert html =~ "1 of 2 sessions (50%) have a cost."
    assert html =~ "Cursor: 1 session without a cost."
    assert html =~ "estimated from token counts and list prices."
    assert html =~ "100% of the tokens have a cost"
  end
end
