defmodule Geared.Activity.Prices do
  @moduledoc """
  Estimates the cost of a model request from its tokens and list prices,
  for agents that report tokens but no cost (Codex). The prices are USD
  per million tokens: `{input, cached input, output}`, in
  `config :geared, :model_prices`.

  The estimate leaves out long context prices (above 272K input tokens),
  cache write prices and fast mode, so it can be low. A model without a
  price gets nil, never zero.
  """

  @doc """
  The estimated cost in USD, or nil. `tokens` has the normalized keys:
  `input_tokens` (without cache reads and writes), `cache_read_tokens`,
  `cache_creation_tokens` and `output_tokens`.
  """
  def estimate(model, tokens) do
    case Application.get_env(:geared, :model_prices, %{})[model] do
      {input, cached, output} ->
        uncached = (tokens["input_tokens"] || 0) + (tokens["cache_creation_tokens"] || 0)

        (uncached * input + (tokens["cache_read_tokens"] || 0) * cached +
           (tokens["output_tokens"] || 0) * output) / 1_000_000

      _ ->
        nil
    end
  end
end
