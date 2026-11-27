defmodule Geared.Analytics.CostQuality do
  @moduledoc """
  Cost against quality for each agent, model or repository, for the
  quadrant of the outcomes page.

  The pull requests are those of `Geared.Analytics.Outcomes.outcomes/1`,
  with the escape of each one from `Geared.Analytics.SlipFlow.flows/1`, so
  the units add up to the "Escaped" line of the page. Direct pushes and
  spend without a pull request are not in it.

  For each unit:

  - Deliveries: the merged pull requests.
  - Escape rate: the escaped deliveries divided by the deliveries, by the
    escape rule of each repository.
  - Cost per delivery: the cost of all pull requests of the unit (merged,
    closed and open, each with its share of the session cost) divided by
    the deliveries. So work that did not merge counts too.
  - The model of a pull request is the model with the most spend in its
    sessions in the window (`main_models/2`).

  A unit with deliveries and cost is plotted. A unit without them has no
  position, so it is listed and not plotted. A plotted unit with fewer
  than `min_deliveries/0` deliveries is low confidence: it has no quadrant,
  and it is not in the medians. The medians need two units with the
  minimum. A unit at the median or below is cheap or safe.
  """

  alias Geared.Rollups

  @units ~w(agent model repository)a
  @min_deliveries 10

  def units, do: @units

  @doc "The minimum number of deliveries of a unit with a quadrant."
  def min_deliveries, do: @min_deliveries

  @doc """
  The model with the most spend in the sessions of each pull request, as a
  map from the URL to the model. The spend comes from the window of
  `filters`, from `session_hour_models`. A tie goes to the first name.
  """
  def main_models(_filters, []), do: %{}

  def main_models(filters, rows) do
    ids = rows |> Enum.flat_map(& &1.sessions) |> Enum.uniq()

    spend =
      Rollups.all(
        "session_hour_models",
        filters,
        """
        SELECT root, model, sum(cost) AS cost FROM rows
        WHERE root = ANY($9) AND model IS NOT NULL AND cost > 0
        GROUP BY 1, 2
        """,
        [ids]
      )
      |> Enum.group_by(& &1.root, &{&1.model, &1.cost})

    for r <- rows,
        models = Enum.flat_map(r.sessions, &Map.get(spend, &1, [])),
        models != [],
        into: %{} do
      {model, _} =
        models
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Enum.map(fn {m, costs} -> {m, Enum.sum(costs)} end)
        |> Enum.min_by(fn {m, cost} -> {-cost, m} end)

      {r.url, model}
    end
  end

  @doc """
  The units of `rows` (`outcomes/1`) and `flows` (`SlipFlow.flows/1`, in
  the same order) by `unit`. `models` maps a URL to its model
  (`main_models/2`). Returns the `plotted` and the `listed` units and the
  two medians. Each plotted unit has `low_confidence` and its `quadrant`.
  """
  def quadrant(rows, flows, unit, models \\ %{}) when unit in @units do
    units =
      rows
      |> Enum.zip(flows)
      |> Enum.group_by(fn {r, _} -> key(r, unit, models) end)
      |> Enum.map(fn {key, pairs} -> numbers(key, pairs) end)
      |> Enum.sort_by(&{-&1.deliveries, &1.name || ""})

    {plotted, listed} = Enum.split_with(units, &(&1.cost_per_delivery != nil))
    confident = Enum.filter(plotted, &(&1.deliveries >= @min_deliveries))
    cost = median(Enum.map(confident, & &1.cost_per_delivery))
    escape = median(Enum.map(confident, & &1.escape))

    %{
      plotted:
        Enum.map(plotted, fn u ->
          low = u.deliveries < @min_deliveries
          quadrant = if cost && not low, do: {u.cost_per_delivery <= cost, u.escape <= escape}
          Map.merge(u, %{low_confidence: low, quadrant: quadrant})
        end),
      listed: listed,
      median_cost: cost,
      median_escape: escape
    }
  end

  @doc "The plain name of a quadrant: `{cheap?, safe?}`."
  def quadrant_label(nil), do: "–"
  def quadrant_label({true, true}), do: "Cheap and safe"
  def quadrant_label({false, true}), do: "Costly but safe"
  def quadrant_label({true, false}), do: "Cheap but risky"
  def quadrant_label({false, false}), do: "Costly and risky"

  defp key(r, :agent, _models), do: r.agent
  defp key(r, :repository, _models), do: r.repo
  defp key(r, :model, models), do: models[r.url]

  defp numbers(key, pairs) do
    deliveries = Enum.count(pairs, fn {_, f} -> f.merged end)
    escaped = Enum.count(pairs, fn {_, f} -> f.escaped end)
    costs = for {r, _} <- pairs, r.cost, do: r.cost
    cost = if costs != [], do: Enum.sum(costs)

    %{
      name: key,
      prs: length(pairs),
      deliveries: deliveries,
      escaped: escaped,
      cost: cost,
      escape: if(deliveries > 0, do: escaped / deliveries),
      cost_per_delivery: if(deliveries > 0 and cost != nil and cost > 0, do: cost / deliveries)
    }
  end

  # One unit has no other side, so the split needs two units.
  defp median(values) when length(values) < 2, do: nil

  defp median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1,
      do: Enum.at(sorted, mid),
      else: (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
  end
end
