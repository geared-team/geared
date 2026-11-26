defmodule Geared.Activity.Prices do
  @moduledoc """
  Estimates the cost of a model request from its tokens and list prices,
  for agents that report tokens but no cost (Codex). The prices are USD
  per million tokens: `{input, cached input, output}` with
  an optional fourth price for cache writes, in `config :geared, :model_prices`.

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
    case split(model, tokens) do
      nil -> nil
      parts -> parts |> Map.values() |> Enum.sum()
    end
  end

  @doc """
  The estimated cost of each token type in USD: `input`, `cache_read`,
  `cache_write` and `output`, or nil without a price. A price has an
  optional fourth value for cache writes, else they cost as input.
  """
  def split(model, tokens) do
    case Application.get_env(:geared, :model_prices, %{})[model] do
      {input, cached, output} -> split(tokens, input, cached, output, input)
      {input, cached, output, write} -> split(tokens, input, cached, output, write)
      _ -> nil
    end
  end

  defp split(tokens, input, cached, output, write) do
    %{
      "input" => (tokens["input_tokens"] || 0) * input / 1_000_000,
      "cache_read" => (tokens["cache_read_tokens"] || 0) * cached / 1_000_000,
      "cache_write" => (tokens["cache_creation_tokens"] || 0) * write / 1_000_000,
      "output" => (tokens["output_tokens"] || 0) * output / 1_000_000
    }
  end
end
