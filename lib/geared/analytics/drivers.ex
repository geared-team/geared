defmodule Geared.Analytics.Drivers do
  @moduledoc """
  Which practices go with better outcomes: for each practice and outcome,
  the rank correlation over the team weeks (`Geared.Analytics.TeamWeeks`).

  - A cell is the Spearman correlation of the practice and the outcome
    over the team weeks with both values, with a 95% interval
    (`Geared.Analytics.Stats.spearman/1`).
  - A cell has no color when it has fewer than #{30} team weeks, when the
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
    {:plan_share, "Plan mode share", :share},
    {:claude_md, "CLAUDE.md size", :not_collected},
    {:mcp_servers, "MCP servers per session", :number},
    {:auto_approve, "Auto-approve share", :share},
    {:relay_share, "Relay share of prompts", :share},
    {:prompt_length, "Median prompt length", :bucket},
    {:parallel, "Parallel sessions", :number}
  ]

  @outcomes [
    {:leverage, "Leverage", :ratio},
    {:cost, "Cost", :usd},
    {:slip, "Slip", :share}
  ]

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

  @doc "The team weeks of the last `weeks` weeks before `now`, for the filters."
  def team_weeks(filters, weeks, now \\ DateTime.utc_now()) do
    filters
    |> TeamWeeks.rows(TeamWeeks.anchor(now), -weeks, -1)
    |> Enum.reject(& &1.withheld)
  end

  @doc """
  One cell for each practice and outcome, as a map from `{practice,
  outcome}`. Each cell has the `status` (`:not_collected`, `:small`,
  `:flat`, `:crosses_zero` or `:ok`), `n`, `rho`, `low`, `high` and the
  `points` behind it: `{practice value, outcome value, row}`.
  """
  def matrix(rows) do
    for {practice, _, kind} <- @practices, {outcome, _, _} <- @outcomes, into: %{} do
      {{practice, outcome}, cell(rows, practice, outcome, kind)}
    end
  end

  defp cell(_rows, _practice, _outcome, :not_collected),
    do: %{status: :not_collected, n: 0, rho: nil, low: nil, high: nil, points: []}

  defp cell(rows, practice, outcome, _kind) do
    points =
      for r <- rows,
          x = Map.get(r, practice),
          y = Map.get(r, outcome),
          x != nil and y != nil,
          do: {x, y, r}

    s = Stats.spearman(Enum.map(points, fn {x, y, _} -> {x, y} end))
    Map.merge(s, %{status: status(s), points: points})
  end

  @doc "The status of a correlation `%{rho, n, low, high}`."
  def status(%{n: n}) when n < @min_team_weeks, do: :small
  def status(%{rho: nil}), do: :flat
  def status(%{low: low, high: high}) when low <= 0 and high >= 0, do: :crosses_zero
  def status(_), do: :ok
end
