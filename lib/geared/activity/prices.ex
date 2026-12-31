defmodule Geared.Activity.Prices do
  @moduledoc """
  The list prices of the models and the cost rule of a model request.

  The prices are USD per million tokens: `{input, cached input, output}`
  with an optional fourth price for cache writes (else they cost as
  input), in `config :geared, :model_prices`. A model maps to one price,
  or to a list of `{from, price}` in date order: each price applies from
  its UTC date (`nil` for the start of the data) until the next one. So a
  price change applies from its date, and older usage keeps the older
  price.

  ## Cost rule

  Geared uses a positive reported cost. It accepts a reported zero only when the request used no tokens.
  Otherwise, Geared estimates the cost from the token counts and the model price at the time of the request.
  ChatGPT accounts include Codex auto-review from October 6, 2026. Other requests without a price give nil.
  Geared ignores estimates that older releases stored with `cost_estimated`.

  Each request uses one rate for its model, speed and full input length.
  Geared uses the standard rate when the agent omits the speed.
  Claude one-hour writes replace the base rate for their share of cache writes.

  ## Where the rule runs

  Geared computes costs when it builds the rollup rows, not at ingest
  (`Geared.Rollups`): the builders join the requests with `sql/0` and use
  `cost_sql/2`. The parts of a window outside the stored hours and the
  session page run the same SQL at read time. A stored rollup row keeps
  the prices of its build, so `Geared.Rollups.reprice/0` queues complete request hours when the fingerprint changes. Pricing every page at read time would
  need every reader of the stored cost to join the requests, which the
  hour and day rows do not keep.

  `estimate/2` and `split/2` give the estimate at the current price, for
  the savings and the context sizes.
  """

  @doc """
  The prices of each model in date order, from the configuration:
  `%{model, from, until, input, cache_read, cache_write, output}`, with
  `from` and `until` as UTC dates or nil for no limit.
  """
  def periods do
    Application.get_env(:geared, :model_prices, %{})
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {model, prices} -> periods(model, prices) end)
  end

  defp periods(model, prices) when is_tuple(prices), do: periods(model, [{nil, prices}])

  defp periods(model, list) when is_list(list) do
    untils = tl(Enum.map(list, &elem(&1, 0))) ++ [nil]

    for {{from, price}, until} <- Enum.zip(list, untils) do
      {input, cached, output, write} = parts(price)

      %{
        model: model,
        from: from,
        until: until,
        input: input / 1,
        cache_read: cached / 1,
        cache_write: write / 1,
        output: output / 1
      }
    end
  end

  defp parts({input, cached, output}), do: {input, cached, output, input}
  defp parts({input, cached, output, write}), do: {input, cached, output, write}

  # https://developers.openai.com/api/docs/pricing
  # https://platform.claude.com/docs/en/about-claude/pricing
  # https://aistudio.google.com/docs/pricing
  @openai ~w(gpt-6.3-astra gpt-6.2-astra gpt-6.2-sol gpt-6.1-sol gpt-6.1-terra gpt-6-astra gpt-6-sol gpt-6-luna)
  @long_context @openai ++ ~w(gpt-5.6-terra gpt-5.6-sol gpt-5.6-luna gpt-5.5)
  @fast @openai ++
          ~w(claude-opus-5 claude-opus-5-5 claude-opus-5-6 claude-fable-5-2 claude-mythos-5-2)
  @ultra ~w(gpt-6.2-sol gpt-6.2-astra)
  @ultra_end ~U[2027-03-01 08:00:00Z]

  defp context(model) when model in @long_context, do: {272_000, 2, 1.5}
  defp context("gemini-3.1-pro-preview"), do: {200_000, 2, 1.5}
  defp context("claude-haiku-5-5"), do: {100_000, 5, 5}
  defp context(_), do: {nil, 1, 1}

  defp speeds(model) when model in @ultra, do: [{"normal", 1}, {"fast", 2}, {"ultrafast", 3}]
  defp speeds("gpt-6.1-sol"), do: [{"normal", 1}, {"fast", 2}, {"ultrafast", 6}]
  defp speeds(model) when model in @fast, do: [{"normal", 1}, {"fast", 2}]
  defp speeds(_), do: [{"normal", 1}]

  # Both the rollups and the Elixir estimates select from these same rates.
  defp rates(p) do
    {threshold, input, output} = context(p.model)

    bands =
      if threshold,
        do: [{0, threshold, 1, 1}, {threshold + 1, nil, input, output}],
        else: [{0, nil, 1, 1}]

    for {speed, multiplier} <- speeds(p.model), {low, high, i, o} <- bands do
      %{
        speed: speed,
        low: low,
        high: high,
        input: p.input * i * multiplier,
        cache_read: p.cache_read * i * multiplier,
        cache_write: p.cache_write * i * multiplier,
        output: p.output * o * multiplier
      }
    end
  end

  @doc "A hash of the price periods and the request cost rule."
  def fingerprint do
    :crypto.hash(:sha256, [sql(), join_sql("e", "p"), cost_sql("e", "p")])
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc "Price rows for a request at a given date, speed and context length."
  def sql do
    rows =
      for p <- periods(), r <- rates(p) do
        "(#{quote_text(p.model)}, #{date(p.from, "-infinity")}, #{date(p.until, "infinity")}, " <>
          "#{quote_text(r.speed)}, #{r.low}, #{r.high || "NULL"}::bigint, " <>
          Enum.map_join(
            [r.input, r.cache_read, r.cache_write, r.output],
            ", ",
            &"#{&1 / 1_000_000}::float8"
          ) <> ")"
      end

    case rows do
      [] ->
        "SELECT NULL::text AS model, NULL::timestamp AS valid_from, NULL::timestamp AS valid_until, NULL::text AS speed, 0 AS low, NULL::bigint AS high, 0::float8 AS input, 0::float8 AS cache_read, 0::float8 AS cache_write, 0::float8 AS output WHERE false"

      rows ->
        "SELECT * FROM (VALUES #{Enum.join(rows, ", ")}) AS v(model, valid_from, valid_until, speed, low, high, input, cache_read, cache_write, output)"
    end
  end

  defp date(nil, infinity), do: "'#{infinity}'::timestamp"
  defp date(%Date{} = d, _infinity), do: "'#{Date.to_iso8601(d)}'::timestamp"

  defp quote_text(v), do: "'" <> String.replace(v, "'", "''") <> "'"

  @doc """
  The join of the events `e` with the price CTE `p` (`sql/0`): the price of
  the model of each request at its time. Only a request reads its model,
  so the join does not read the data of the other events.
  """
  def join_sql(e, p) do
    length =
      Enum.map_join(
        ~w(input_tokens cache_read_tokens cache_creation_tokens),
        " + ",
        &count_sql(e, &1)
      )

    """
    LEFT JOIN #{p} ON #{p}.model = CASE WHEN #{e}.kind = 'request' THEN #{e}.data->>'model' END
      AND #{e}.time >= #{p}.valid_from AND #{e}.time < #{p}.valid_until
      AND #{p}.speed = coalesce(#{e}.data->>'speed', 'normal')
      AND (#{length}) BETWEEN #{p}.low AND coalesce(#{p}.high, 'infinity'::float8)
    """
  end

  defp count_sql(e, key), do: "coalesce((#{e}.data->>'#{key}')::float8, 0)"

  @tokens [
    {"input", "input_tokens"},
    {"cache_read", "cache_read_tokens"},
    {"cache_write", "cache_creation_tokens"},
    {"output", "output_tokens"}
  ]

  @doc "Whether a request has a usable reported cost."
  def reported_sql(e) do
    counts = Enum.map_join(@tokens, ", ", fn {_, key} -> "(#{e}.data->>'#{key}')::bigint" end)
    cost = "(#{e}.data->>'cost_usd')::float8"

    """
    (#{cost} IS NOT NULL AND NOT coalesce((#{e}.data->>'cost_estimated')::boolean, false)
      AND (#{cost} > 0 OR (#{cost} = 0 AND greatest(0, #{counts}) = 0)))
    """
  end

  @doc "The estimate of each token type of the event `e` at the price `p`, as SQL."
  def parts_sql(e, p) do
    # Ultrafast changes from 3x to 6x at midnight Pacific on March 1.
    factor =
      "CASE WHEN #{p}.speed = 'ultrafast' AND #{p}.model IN (#{Enum.map_join(@ultra, ", ", &quote_text/1)}) AND #{e}.time >= '#{DateTime.to_naive(@ultra_end)}'::timestamp THEN 2 ELSE 1 END"

    for {part, key} <- @tokens, into: %{} do
      base = "#{count_sql(e, key)} * #{p}.#{part}"

      amount =
        if part == "cache_write" do
          "(#{base} + #{count_sql(e, "cache_creation_1h_tokens")} * (2 * #{p}.input - #{p}.cache_write))"
        else
          base
        end

      {part, "#{amount} * #{factor}"}
    end
  end

  @doc """
  The cost of the event `e` with the price `p` by the cost rule: the
  reported cost, else zero for included reviews, else the estimate or NULL.
  """
  def cost_sql(e, p) do
    estimate = parts_sql(e, p) |> Map.values() |> Enum.join(" + ")

    """
    CASE WHEN #{reported_sql(e)} THEN (#{e}.data->>'cost_usd')::float8
         WHEN #{included_sql(e)} THEN 0::float8
         ELSE #{estimate} END
    """
  end

  # https://help.openai.com/en/articles/12642688
  # Older events kept the ChatGPT account ID but dropped auth_mode.
  defp included_sql(e) do
    """
    (#{e}.agent = 'codex' AND #{e}.data->>'model' = 'codex-auto-review'
      AND #{e}.time >= '2026-10-06'::timestamp
      AND coalesce(lower(#{e}.attributes->>'auth_mode') = 'chatgpt',
                   #{e}.attributes->>'user.account_id' ~ '[^[:space:]]'))
    """
  end

  @doc "Whether the cost of the event `e` with the price `p` is an estimate, as SQL."
  def estimated_sql(e, p),
    do: "(NOT #{reported_sql(e)} AND #{p}.model IS NOT NULL AND #{included_sql(e)} IS NOT TRUE)"

  @doc "The usable reported cost, or nil when the request needs a price."
  def reported(%{"cost_usd" => cost} = data) when is_number(cost) and cost >= 0 do
    cond do
      data["cost_estimated"] -> nil
      cost > 0 -> cost
      Enum.any?(@tokens, fn {_, key} -> (data[key] || 0) > 0 end) -> nil
      true -> cost
    end
  end

  def reported(_data), do: nil

  @doc """
  The estimated cost in USD on the given date, or nil. `tokens` has the
  normalized keys: `input_tokens` (without cache reads and writes),
  `cache_read_tokens`, `cache_creation_tokens` and `output_tokens`.
  """
  def estimate(model, tokens, date \\ DateTime.utc_now()) do
    case split(model, tokens, date) do
      nil -> nil
      parts -> parts |> Map.values() |> Enum.sum()
    end
  end

  @doc """
  The estimated cost of each token type in USD on the given date:
  `input`, `cache_read`, `cache_write` and `output`, or nil without a price.
  """
  def split(model, tokens, date \\ DateTime.utc_now()) do
    with prices when is_map(prices) <- million_prices(model, tokens, date) do
      for {part, key} <- @tokens,
          into: %{},
          do: {part, (tokens[key] || 0) * prices[part] / 1_000_000}
    end
  end

  @doc "USD per million tokens for this request, with a weighted price for mixed cache writes."
  def million_prices(model, tokens, at) do
    date = if is_struct(at, DateTime), do: DateTime.to_date(at), else: at
    speed = tokens["speed"] || "normal"

    size =
      Enum.sum_by(~w(input_tokens cache_read_tokens cache_creation_tokens), &(tokens[&1] || 0))

    with p when is_map(p) <- price_on(model, date),
         r when is_map(r) <-
           Enum.find(
             rates(p),
             &(&1.speed == speed and size >= &1.low and (is_nil(&1.high) or size <= &1.high))
           ) do
      writes = tokens["cache_creation_tokens"] || 0
      share = if writes > 0, do: (tokens["cache_creation_1h_tokens"] || 0) / writes, else: 0
      extra = if model in @ultra and speed == "ultrafast" and after_promotion?(at), do: 2, else: 1

      %{
        "input" => r.input * extra,
        "cache_read" => r.cache_read * extra,
        "cache_write" => (r.cache_write + share * (2 * r.input - r.cache_write)) * extra,
        "output" => r.output * extra
      }
    end
  end

  defp after_promotion?(%DateTime{} = at), do: DateTime.compare(at, @ultra_end) != :lt
  defp after_promotion?(%Date{} = day), do: after_promotion?(DateTime.new!(day, ~T[00:00:00]))

  defp price_on(model, date) do
    case Application.get_env(:geared, :model_prices, %{})[model] do
      nil ->
        nil

      prices ->
        model
        |> periods(prices)
        |> Enum.find(fn p ->
          (p.from == nil or Date.compare(p.from, date) != :gt) and
            (p.until == nil or Date.compare(date, p.until) == :lt)
        end)
    end
  end
end
