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

  The cost of a request is the cost that the agent reports (Claude Code
  and OpenCode send `cost_usd`). A request without a reported cost (Codex,
  Gemini CLI, Cursor) gets an estimate: its stored tokens times the price of its
  model at its time. Codex auto-review is included for ChatGPT accounts
  from October 6, 2026. Other requests without a price give nil. Older
  releases stored the estimate in the event with `cost_estimated`, and the
  rule ignores that stored value, so old events get the current prices too.

  The estimate leaves out long context prices (above 272K input tokens for
  OpenAI, above 200K for Gemini 3.1 Pro) and fast mode, so it can be low.

  ## Where the rule runs

  Geared computes costs when it builds the rollup rows, not at ingest
  (`Geared.Rollups`): the builders join the requests with `sql/0` and use
  `cost_sql/2`. The parts of a window outside the stored hours and the
  session page run the same SQL at read time. A stored rollup row keeps
  the prices of its build, so `Geared.Rollups.reprice/0` queues sessions
  with an estimated or unpriced request when the fingerprint changes. Pricing every page at read time would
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

  @doc "A hash of the price periods and the request cost rule."
  def fingerprint do
    :crypto.hash(:sha256, :erlang.term_to_binary({periods(), cost_sql("e", "p")}))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc """
  The SQL of the price periods, for a CTE: `model`, `valid_from`,
  `valid_until` (timestamps without a zone, UTC) and the four prices of one
  token. It has no rows without prices.
  """
  def sql do
    rows =
      for p <- periods() do
        "(#{quote_text(p.model)}, #{date(p.from, "-infinity")}, #{date(p.until, "infinity")}, " <>
          Enum.map_join(
            [p.input, p.cache_read, p.cache_write, p.output],
            ", ",
            &"#{&1 / 1_000_000}::float8"
          ) <> ")"
      end

    case rows do
      [] ->
        "SELECT NULL::text AS model, NULL::timestamp AS valid_from, NULL::timestamp AS valid_until, 0::float8 AS input, 0::float8 AS cache_read, 0::float8 AS cache_write, 0::float8 AS output WHERE false"

      rows ->
        "SELECT * FROM (VALUES #{Enum.join(rows, ", ")}) AS v(model, valid_from, valid_until, input, cache_read, cache_write, output)"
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
  def join_sql(e, p),
    do:
      "LEFT JOIN #{p} ON #{p}.model = CASE WHEN #{e}.kind = 'request' THEN #{e}.data->>'model' END AND #{e}.time >= #{p}.valid_from AND #{e}.time < #{p}.valid_until"

  @doc "Whether the agent reported the cost of the request in the event `e`."
  def reported_sql(e),
    do:
      "(#{e}.data ? 'cost_usd' AND NOT coalesce((#{e}.data->>'cost_estimated')::boolean, false))"

  @doc "The estimate of each token type of the event `e` at the price `p`, as SQL."
  def parts_sql(e, p) do
    for {part, tokens} <- [
          {"input", "input_tokens"},
          {"cache_read", "cache_read_tokens"},
          {"cache_write", "cache_creation_tokens"},
          {"output", "output_tokens"}
        ],
        into: %{},
        do: {part, "coalesce((#{e}.data->>'#{tokens}')::float8, 0) * #{p}.#{part}"}
  end

  @doc """
  The cost of the event `e` with the price `p` by the cost rule: the
  reported cost, else zero for included reviews, else the estimate or NULL.
  """
  def cost_sql(e, p) do
    estimate = parts_sql(e, p) |> Map.values() |> Enum.join(" + ")
    # https://help.openai.com/en/articles/12642688
    # Older events kept the ChatGPT account ID but dropped auth_mode.
    """
    CASE WHEN #{reported_sql(e)} THEN (#{e}.data->>'cost_usd')::float8
         WHEN #{e}.agent = 'codex' AND #{e}.data->>'model' = 'codex-auto-review'
          AND #{e}.time >= '2026-10-06'::timestamp
          AND coalesce(lower(#{e}.attributes->>'auth_mode') = 'chatgpt',
                       #{e}.attributes->>'user.account_id' ~ '[^[:space:]]') THEN 0::float8
         ELSE #{estimate} END
    """
  end

  @doc "Whether the cost of the event `e` with the price `p` is an estimate, as SQL."
  def estimated_sql(e, p), do: "(NOT #{reported_sql(e)} AND #{p}.model IS NOT NULL)"

  @doc """
  The reported cost of a request from its event data, or nil when the cost
  is an estimate or missing.
  """
  def reported(%{"cost_usd" => cost} = data) when is_number(cost),
    do: if(data["cost_estimated"], do: nil, else: cost)

  def reported(_data), do: nil

  @doc """
  The estimated cost in USD on the given date, or nil. `tokens` has the
  normalized keys: `input_tokens` (without cache reads and writes),
  `cache_read_tokens`, `cache_creation_tokens` and `output_tokens`.
  """
  def estimate(model, tokens, date \\ Date.utc_today()) do
    case split(model, tokens, date) do
      nil -> nil
      parts -> parts |> Map.values() |> Enum.sum()
    end
  end

  @doc """
  The estimated cost of each token type in USD on the given date:
  `input`, `cache_read`, `cache_write` and `output`, or nil without a price.
  """
  def split(model, tokens, date \\ Date.utc_today()) do
    case price_on(model, date) do
      nil ->
        nil

      p ->
        %{
          "input" => (tokens["input_tokens"] || 0) * p.input / 1_000_000,
          "cache_read" => (tokens["cache_read_tokens"] || 0) * p.cache_read / 1_000_000,
          "cache_write" => (tokens["cache_creation_tokens"] || 0) * p.cache_write / 1_000_000,
          "output" => (tokens["output_tokens"] || 0) * p.output / 1_000_000
        }
    end
  end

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
