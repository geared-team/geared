defmodule Geared.Analytics.TokenUsage do
  @moduledoc """
  Token use in retained raw requests for the current tenant. Retention can remove requests that still contribute to the spend summaries.
  """

  import Ecto.Query
  alias Geared.Activity.{Event, Prices, SessionFacts}
  alias Geared.Analytics.SessionScope
  alias Geared.{Repo, Retention}

  @empty %{
    requests: 0,
    speed_known: 0,
    priced: 0,
    comparable: 0,
    cache_priced: 0,
    tokens: 0,
    input_tokens: 0,
    output_tokens: 0,
    cache_read_tokens: 0,
    cache_write_tokens: 0,
    cost: nil,
    standard_delta: nil,
    read_savings: nil,
    write_premium: nil,
    net_savings: nil
  }

  @doc """
  Returns the total and rows by speed, model, plan and cache lifetime. The current raw retention limit is `raw_days` or nil for unlimited retention.

  The report gives `speed_coverage` as the fraction of retained requests with a known speed, or nil for no requests. When speed is unknown, estimates use standard prices. The standard delta subtracts the standard list cost from the list cost at the recorded speed. It requires a known speed and both prices.
  Cache savings compare reads and writes with uncached input at the same speed and context length. Savings can be negative.
  Amounts are USD. Each sum excludes missing amounts and stays nil without observations. The counts are `priced` for cost, `comparable` for speed and `cache_priced` for cache savings.

  The cache lifetime rows count only writes. A mixed request contributes to both lifetimes, with its own token count for each.
  """
  def report(filters) do
    {sql, params} = requests(filters)
    initial = %{total: @empty, by_speed: %{}, by_model: %{}, by_plan: %{}, by_ttl: %{}}

    {:ok, result} =
      Repo.transact(fn ->
        totals =
          Repo.get_dynamic_repo()
          |> Ecto.Adapters.SQL.stream(sql, params)
          |> Stream.flat_map(& &1.rows)
          |> Enum.reduce(initial, &add/2)

        {:ok, totals}
      end)

    %{
      total: result.total,
      speed_coverage:
        if(result.total.requests > 0, do: result.total.speed_known / result.total.requests),
      by_speed: rows(result.by_speed),
      by_model: rows(result.by_model),
      by_plan: rows(result.by_plan),
      by_ttl: rows(result.by_ttl),
      raw_days: Retention.raw_days()
    }
  end

  defp requests(filters) do
    candidates =
      from e in Event,
        where: e.kind == "request" and e.time >= ^filters.since and e.time < ^filters.until,
        select: map(e, [:session_id, :kind, :time, :agent, :attributes, :data])

    plans =
      from f in SessionFacts,
        where: f.session_id in subquery(from c in "candidates", select: c.session_id),
        group_by: f.session_id,
        select: %{session_id: f.session_id, plan: max(f.plan)}

    scoped =
      from [e, _] in SessionScope.join_facts(candidates, filters),
        join: p in subquery(plans),
        on: p.session_id == e.session_id,
        select: {e.kind, e.time, e.agent, e.attributes, e.data, p.plan}

    {sql, params} = Repo.to_sql(:all, scoped)

    # Prices applies the reported cost and included review rules in SQL.
    {"""
     WITH e(kind, time, agent, attributes, data, plan) AS (#{sql}), pr AS (#{Prices.sql()})
     SELECT e.time, e.data, e.plan, #{Prices.cost_sql("e", "pr")}
     FROM e #{Prices.join_sql("e", "pr")}
     """, params}
  end

  defp add([time, data, plan, cost], acc) do
    at = DateTime.from_naive!(time, "Etc/UTC")
    model = data["model"]
    speed = data["speed"]
    input = data["input_tokens"] || 0
    output = data["output_tokens"] || 0
    read = data["cache_read_tokens"] || 0
    write = data["cache_creation_tokens"] || 0
    rates = Prices.million_prices(model, data, at)

    delta =
      if speed && rates do
        standard = Prices.estimate(model, Map.put(data, "speed", "normal"), at)
        if standard, do: Prices.estimate(model, data, at) - standard
      end

    savings = if rates, do: read * (rates["input"] - rates["cache_read"]) / 1_000_000
    premium = if rates, do: write * (rates["cache_write"] - rates["input"]) / 1_000_000

    row = %{
      requests: 1,
      speed_known: count(speed),
      priced: count(cost),
      comparable: count(delta),
      cache_priced: count(rates),
      cost: cost,
      standard_delta: delta,
      tokens: input + output + read + write,
      input_tokens: input,
      output_tokens: output,
      cache_read_tokens: read,
      cache_write_tokens: write,
      read_savings: savings,
      write_premium: premium,
      net_savings: if(rates, do: savings - premium)
    }

    %{
      total: sum(acc.total, row),
      by_speed: group(acc.by_speed, speed, row),
      by_model: group(acc.by_model, model, row),
      by_plan: group(acc.by_plan, plan, row),
      by_ttl: writes(acc.by_ttl, data, write)
    }
  end

  defp writes(groups, data, total) do
    short = data["cache_creation_5m_tokens"] || 0
    long = data["cache_creation_1h_tokens"] || 0

    for {key, n} <- [{"5m", short}, {"1h", long}, {"unknown", total - short - long}],
        n > 0,
        reduce: groups do
      acc -> group(acc, key, %{requests: 1, cache_write_tokens: n})
    end
  end

  defp count(nil), do: 0
  defp count(_), do: 1

  defp group(groups, key, row), do: Map.update(groups, key || "unknown", row, &sum(&1, row))

  defp sum(left, right) do
    Map.merge(left, right, fn
      _, nil, b -> b
      _, a, nil -> a
      _, a, b -> a + b
    end)
  end

  defp rows(groups) do
    groups
    |> Enum.map(fn {key, row} -> Map.put(row, :key, key) end)
    |> Enum.sort_by(&{-&1.requests, &1.key})
  end
end
