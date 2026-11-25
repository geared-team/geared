defmodule Geared.Import.Prices do
  @moduledoc """
  List prices in USD per million tokens, used to estimate cost when an agent
  does not report it, for example for imported Claude Code transcripts.

  Claude Code reports its own cost over OpenTelemetry. Geared uses that value
  and marks only computed values as estimated. Codex has no entry: Geared
  shows its tokens and leaves its cost empty.

  Source: Anthropic first-party API list prices. Cache writes cost 1.25 times
  the input price for the 5-minute TTL and 2 times for the 1-hour TTL. Fast
  mode costs 2 times the standard price. Long-context surcharges are not
  included. Add or change entries with `config :geared, :prices`.
  """

  # {input, output, cache read}
  @defaults %{
    "claude-fable-5-2" => {8.0, 40.0, 0.20},
    "claude-fable-5-1" => {10.0, 50.0, 0.25},
    "claude-fable-5" => {10.0, 50.0, 1.0},
    "claude-opus-5-5" => {4.0, 20.0, 0.20},
    "claude-opus-5" => {5.0, 25.0, 0.50},
    "claude-opus-4-8" => {5.0, 25.0, 0.50},
    "claude-opus-4-7" => {5.0, 25.0, 0.50},
    "claude-opus-4-6" => {5.0, 25.0, 0.50},
    "claude-sonnet-5-5" => {2.0, 10.0, 0.10},
    "claude-sonnet-5" => {2.0, 10.0, 0.20},
    "claude-sonnet-4-6" => {3.0, 15.0, 0.30},
    "claude-haiku-5-5" => {0.10, 0.50, 0.01},
    "claude-haiku-4-5" => {1.0, 5.0, 0.10}
  }

  @doc """
  Estimated cost in USD, or nil when the model has no price.

  `usage` has the normalized token keys. `cache_creation_1h_tokens` is the
  part of `cache_creation_tokens` that used the 1-hour TTL.
  """
  def cost(model, usage, speed \\ nil) do
    case Map.get(prices(), model) do
      {input, output, read} ->
        written = usage["cache_creation_tokens"] || 0
        written_1h = min(usage["cache_creation_1h_tokens"] || 0, written)

        dollars =
          (usage["input_tokens"] || 0) * input + (usage["output_tokens"] || 0) * output +
            (usage["cache_read_tokens"] || 0) * read + (written - written_1h) * input * 1.25 +
            written_1h * input * 2.0

        dollars / 1_000_000 * if(speed == "fast", do: 2, else: 1)

      nil ->
        nil
    end
  end

  defp prices, do: Map.merge(@defaults, Application.get_env(:geared, :prices, %{}))
end
