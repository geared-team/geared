defmodule Geared.Analytics.Drivers do
  @moduledoc """
  Which practices go with better outcomes: for each practice and outcome,
  the rank correlation over the team weeks (`Geared.Analytics.TeamWeeks`),
  or over the weeks of the org when the org does not use teams.

  - A cell is the Spearman correlation of the practice and the outcome
    over the weeks with both values, with a 95% interval
    (`Geared.Analytics.Stats.spearman/1`).
  - A cell has no verdict when it has fewer than #{30} weeks, when the
    practice or the outcome does not vary, or when the interval includes
    zero.
  - The weeks of one team are not independent, and a third factor (the
    kind of work, the size of the team) can drive both values. So the
    interval is too narrow, and a correlation is not proof of a cause.
  """

  alias Geared.Analytics.{Stats, TeamWeeks}

  @min_team_weeks 30
  @min_trend 20

  @practices [
    {:plan_share, "Share of turns in plan mode"},
    {:mcp_servers, "MCP servers per session"},
    {:auto_approve, "Share of tool calls approved by a rule"},
    {:relay_share, "Share of prompts that only continue, retry or paste an error"},
    {:prompt_length, "Median prompt length"},
    {:parallel, "Parallel sessions, on average at the same time"}
  ]

  # Each outcome of `Geared.Analytics.TeamWeeks` and its metric in the
  # registry (`GearedWeb.Metrics`), which gives its name.
  @outcomes [leverage: :leverage, cost: :cost_per_change, slip: :escape_rate]

  def practices, do: @practices
  def outcomes, do: @outcomes
  def min_team_weeks, do: @min_team_weeks
  def min_trend, do: @min_trend

  @doc """
  The smoothed trend of `{x, y}` pairs with its 95% band
  (`Geared.Analytics.Stats.loess_band/2`), on 24 points from the smallest
  to the largest x. Nil for fewer than #{@min_trend} pairs or without
  spread in x.
  """
  def trend(pairs) when length(pairs) >= @min_trend do
    {lo, hi} = pairs |> Enum.map(&elem(&1, 0)) |> Enum.min_max()

    if hi > lo do
      Stats.loess_band(pairs, for(i <- 0..23, do: lo + (hi - lo) * i / 23))
    end
  end

  def trend(_pairs), do: nil

  @doc """
  The weeks of the last `weeks` weeks before `now`, for the filters: one
  row for each team and week, or one row for each week of the org with
  `by` `:org` (`Geared.Analytics.TeamWeeks.rows/5`).
  """
  def team_weeks(filters, weeks, now \\ DateTime.utc_now(), by \\ :team),
    do: TeamWeeks.rows(filters, TeamWeeks.anchor(now), -weeks, -1, by)

  @doc """
  One cell for each practice and outcome, as a map from `{practice,
  outcome}`. Each cell has the `status` (`:small`, `:flat`,
  `:crosses_zero` or `:ok`), `n`, `rho`, `low` and `high`.
  """
  def matrix(rows) do
    for {practice, _} <- @practices, {outcome, _} <- @outcomes, into: %{} do
      {{practice, outcome}, cell(rows, practice, outcome)}
    end
  end

  defp cell(rows, practice, outcome) do
    pairs =
      for r <- rows,
          x = Map.get(r, practice),
          y = Map.get(r, outcome),
          x != nil and y != nil,
          do: {x, y}

    s = Stats.spearman(pairs)
    Map.put(s, :status, status(s))
  end

  @doc "The status of a correlation `%{rho, n, low, high}`."
  def status(%{n: n}) when n < @min_team_weeks, do: :small
  def status(%{rho: nil}), do: :flat
  def status(%{low: low, high: high}) when low <= 0 and high >= 0, do: :crosses_zero
  def status(_), do: :ok
end
