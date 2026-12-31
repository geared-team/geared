defmodule GearedWeb.Format do
  @moduledoc "Formats numbers, money, durations and agent names for the pages."

  @agents %{
    "claude_code" => "Claude Code",
    "codex" => "Codex",
    "gemini_cli" => "Gemini CLI",
    "cursor" => "Cursor",
    "opencode" => "OpenCode"
  }

  def agent_label(agent), do: Map.get(@agents, agent, agent || "unknown")

  @doc "The name of a team in a row. Rows of people without a team have a nil team."
  def team_label(nil), do: "No team"
  def team_label(team), do: team

  @doc """
  The color of each agent, the same on every chart. The four validated
  categorical colors go to the first four agents, and the rest are gray.
  """
  def agent_color("claude_code"), do: "var(--chart-1)"
  def agent_color("codex"), do: "var(--chart-2)"
  def agent_color("gemini_cli"), do: "var(--chart-3)"
  def agent_color("cursor"), do: "var(--chart-4)"
  def agent_color(_agent), do: "var(--muted-foreground)"

  @doc "When an ingest token sent its last request, to the nearest 5 minutes."
  def last_used(%{last_used_at: nil}), do: "Never"
  def last_used(%{last_used_at: at}), do: Calendar.strftime(at, "%Y-%m-%d %H:%M UTC")

  def int(nil), do: "0"
  def int(n), do: n |> round() |> Integer.to_string()

  @doc """
  Money in USD with 2 decimals. Nil is a cost that Geared does not know,
  such as the requests of a model without a list price: "not priced",
  never $0. A cost above 0 and under one cent shows "<$0.01", never
  "$0.00".
  """
  def usd(nil), do: "not priced"

  def usd(%Decimal{} = value) do
    cond do
      Decimal.negative?(value) ->
        "-" <> usd(Decimal.abs(value))

      Decimal.positive?(value) and Decimal.lt?(value, "0.01") ->
        "<$0.01"

      true ->
        cents = value |> Decimal.round(2, :half_up) |> Decimal.mult(100) |> Decimal.to_integer()

        "$" <>
          group(Integer.to_string(div(cents, 100))) <>
          "." <> String.pad_leading(Integer.to_string(rem(cents, 100)), 2, "0")
    end
  end

  def usd(n) when n > 0 and n < 0.01, do: "<$0.01"
  def usd(n) when n < 0, do: "-" <> usd(-n)

  def usd(n) do
    [whole, cents] = String.split(:erlang.float_to_binary(n * 1.0, decimals: 2), ".")
    "$" <> group(whole) <> "." <> cents
  end

  @doc "A whole number with grouped thousands: \"4,225\"."
  def grouped(n), do: group(Integer.to_string(round(n)))

  @doc "Whole dollars with grouped thousands: \"$8,784\"."
  def usd_whole(n), do: "$" <> group(Integer.to_string(round(n)))

  defp group(digits) do
    digits
    |> String.reverse()
    |> String.graphemes()
    |> Enum.chunk_every(3)
    |> Enum.map_join(",", &Enum.join/1)
    |> String.reverse()
  end

  @doc "Axis labels: whole dollars above $100, three decimals below $0.10."
  def usd_short(n) when n >= 100, do: "$#{round(n)}"

  def usd_short(n) when n > 0 and n < 0.1,
    do: "$" <> :erlang.float_to_binary(n * 1.0, decimals: 3)

  def usd_short(n), do: usd(n)

  def compact(nil), do: "0"
  def compact(n) when n >= 1_000_000_000, do: "#{Float.round(n / 1_000_000_000, 1)}B"
  def compact(n) when n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)}M"
  def compact(n) when n >= 1_000, do: "#{Float.round(n / 1_000, 1)}k"
  def compact(n), do: int(n)

  def duration(nil), do: "0 s"
  def duration(seconds) when seconds < 60, do: "#{Float.round(seconds * 1.0, 1)} s"
  def duration(seconds) when seconds < 3600, do: "#{round(seconds / 60)} min"
  def duration(seconds), do: "#{Float.round(seconds / 3600, 1)} h"

  @doc "A count of sessions with its noun: \"1 session\", \"3 sessions\"."
  def sessions_text(1), do: "1 session"
  def sessions_text(n), do: "#{int(n)} sessions"

  def share(_part, total) when total == nil or total == 0, do: 0
  def share(part, total), do: Float.round(100 * (part || 0) / total, 1)

  @doc "A share with no total is undefined, so it shows a dash."
  def share_label(_part, total) when total == nil or total == 0, do: "–"
  def share_label(part, total), do: "#{share(part, total)}%"

  @doc """
  Leverage, deliveries per human hour, with 2 decimals on every page, so
  ratios below 1 per hour still compare. A value above 0 that rounds to
  0.00 shows as "<0.01".
  """
  def deliveries_per_hour(n) when n > 0 and n < 0.005, do: "<0.01"
  def deliveries_per_hour(n), do: :erlang.float_to_binary(n * 1.0, decimals: 2)

  def ratio(_num, den) when den == nil or den == 0, do: "–"
  def ratio(num, den), do: "#{Float.round((num || 0) / den, 1)}x"

  def ago(time) do
    seconds = DateTime.diff(DateTime.utc_now(), time)

    cond do
      seconds < 60 -> "just now"
      seconds < 3600 -> "#{div(seconds, 60)} min ago"
      seconds < 86_400 -> "#{div(seconds, 3600)} h ago"
      true -> "#{div(seconds, 86_400)} d ago"
    end
  end

  def size_label(bytes) when bytes < 0, do: "-" <> size_label(-bytes)

  def size_label(bytes) when bytes >= 1_073_741_824,
    do: "#{Float.round(bytes / 1_073_741_824, 1)} GiB"

  def size_label(bytes) when bytes >= 1_048_576, do: "#{Float.round(bytes / 1_048_576, 1)} MiB"
  def size_label(bytes) when bytes >= 1024, do: "#{Float.round(bytes / 1024, 1)} KiB"
  def size_label(bytes), do: "#{bytes} B"
end
