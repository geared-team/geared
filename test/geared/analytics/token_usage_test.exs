defmodule Geared.Analytics.TokenUsageTest do
  use Geared.DataCase, async: true

  alias Geared.Activity
  alias Geared.Activity.Event
  alias Geared.Analytics.TokenUsage
  alias Geared.Retention

  @start ~U[2027-03-01 07:59:59.000000Z]
  @filters %{teams: :all, since: @start, until: DateTime.add(@start, 2)}

  defp insert(id, data, opts \\ []) do
    row = %{
      session_id: id,
      source: "otel",
      name: "claude_code.api_request",
      agent: opts[:agent] || "claude_code",
      kind: opts[:kind] || "request",
      time: opts[:time] || @start,
      attributes: opts[:attrs] || %{},
      data: data
    }

    assert Activity.insert(Event, [row]) == 1
  end

  test "mixed writes pay the premium once and a reported price does not change list comparisons" do
    insert("mixed", %{
      "model" => "claude-opus-5-5",
      "speed" => "fast",
      "cost_usd" => 9.0,
      "cache_read_tokens" => 200_000,
      "cache_creation_tokens" => 100_000,
      "cache_creation_5m_tokens" => 40_000,
      "cache_creation_1h_tokens" => 60_000,
      "output_tokens" => 1_000
    })

    report = TokenUsage.report(@filters)
    assert [%{key: "fast"} = fast] = report.by_speed
    assert fast.cost == 9.0
    assert fast.tokens == 301_000
    assert_in_delta fast.standard_delta, 0.74, 1.0e-9
    assert_in_delta fast.read_savings, 1.52, 1.0e-9
    assert_in_delta fast.write_premium, 0.56, 1.0e-9
    assert_in_delta fast.net_savings, 0.96, 1.0e-9

    assert Enum.map(report.by_ttl, &{&1.key, &1.cache_write_tokens}) == [
             {"1h", 60_000},
             {"5m", 40_000}
           ]
  end

  test "exact promotion boundary and full context apply before aggregation" do
    for i <- 0..1 do
      insert(
        "ultra-#{i}",
        %{
          "model" => "gpt-6.2-sol",
          "speed" => "ultrafast",
          "input_tokens" => 100_000,
          "cache_read_tokens" => 200_000
        },
        agent: "codex",
        time: DateTime.add(@start, i)
      )
    end

    report = TokenUsage.report(@filters)
    assert [%{key: "gpt-6.2-sol", requests: 2, comparable: 2} = model] = report.by_model
    assert_in_delta model.cost, 3.96, 1.0e-9
    assert_in_delta model.standard_delta, 3.08, 1.0e-9
    assert_in_delta model.net_savings, 6.84, 1.0e-9
  end

  test "missing speed, lifetime and price stay distinct from zero and included reviews" do
    insert("legacy", %{"model" => "claude-opus-5-5", "cache_creation_tokens" => 100_000})
    insert("unpriced", %{"model" => "other", "speed" => "fast", "cache_read_tokens" => 10})

    insert("review", %{"model" => "codex-auto-review"},
      agent: "codex",
      attrs: %{"auth_mode" => "chatgpt"}
    )

    insert("standard", %{"model" => "claude-opus-5-5", "speed" => "normal", "input_tokens" => 100})

    report = TokenUsage.report(@filters)
    assert report.speed_coverage == 0.5
    assert %{requests: 4, speed_known: 2, priced: 3, comparable: 1} = report.total
    assert [%{key: "unknown", cache_write_tokens: 100_000}] = report.by_ttl
    speeds = Map.new(report.by_speed, &{&1.key, &1})
    assert speeds["unknown"].cost == 0.5
    assert speeds["unknown"].standard_delta == nil
    assert_in_delta speeds["unknown"].net_savings, -0.1, 1.0e-9
    assert speeds["normal"].standard_delta == 0
    assert %{cost: nil, net_savings: nil, cache_read_tokens: 10} = speeds["fast"]
    assert Enum.find(report.by_model, &(&1.key == "codex-auto-review")).cost == 0
  end

  test "merged facts scope retained requests once across time, team, person and agent" do
    attrs = %{"user.email" => "a@example.test", "team.name" => "Blue", "anthropic.plan" => "max"}
    insert("in", %{}, kind: "prompt", attrs: attrs, time: DateTime.add(@start, -1))
    insert("in", %{"input_tokens" => 42})
    insert("end", %{}, attrs: attrs, time: @filters.until)
    insert("before", %{}, attrs: attrs, time: DateTime.add(@start, -1))
    insert("other", %{}, attrs: attrs, agent: "codex")
    insert("red", %{}, attrs: %{attrs | "team.name" => "Red"})
    insert("other-person", %{}, attrs: %{attrs | "user.email" => "b@example.test"})

    filters =
      Map.merge(@filters, %{teams: ["blue"], person: "a@example.test", agent: "claude_code"})

    assert {:ok, _} = Retention.save_setting(%{raw_days: 32})

    assert %{raw_days: 32, by_plan: [%{key: "max", requests: 1, tokens: 42}]} =
             TokenUsage.report(filters)

    Retention.delete_before(@filters.until)

    assert %{speed_coverage: nil, total: %{requests: 0, cost: nil}, by_plan: []} =
             TokenUsage.report(filters)
  end

  unless Application.compile_env(:geared, :cloud) do
    test "the report reads from the selected tenant even when the caller has matching data" do
      person = "token-usage@example.test"
      filters = Map.put(@filters, :person, person)
      insert("private", %{"input_tokens" => 13}, attrs: %{"user.email" => person})
      assert TokenUsage.report(filters).total.tokens == 13

      Geared.Tenant.run(:demo, fn ->
        assert TokenUsage.report(filters).total.requests == 0
      end)
    end
  end
end
