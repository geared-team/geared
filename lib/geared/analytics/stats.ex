defmodule Geared.Analytics.Stats do
  @moduledoc """
  The statistics of the change impact, the parallel sessions chart and the
  practice drivers. Pure functions on lists of numbers.

  - `spearman/1`: the rank correlation, with ties at their average rank,
    and a 95% interval from the Fisher transform with the variance
    1.06 / (n - 3) of Fieller, Hartley and Pearson (1957).
  - `did/1`: the difference in differences of four groups of values.
  - `team_shift/1`: the change from before to after within each team.
  - `bootstrap/3`: an estimate with a 95% bootstrap band.
  - `resample/3`: a bootstrap with a fixed seed, so a page shows the same
    band at each load.
  - `loess/3`: a local linear smoother with tricube weights.
  - `ratio/3`, `relative/5` and `rate_difference/5`: two groups of
    weighted items, such as the sessions with and without a skill. The
    delta method gives the interval of a ratio of sums, and Newcombe's
    method with Wilson intervals (`wilson/3`) the interval of a difference
    of two shares.
  """

  def mean([]), do: nil
  def mean(xs), do: Enum.sum(xs) / length(xs)

  @doc "The value at share `p` (0 to 1) of a list, by linear interpolation."
  def quantile([], _p), do: nil

  def quantile(xs, p) do
    sorted = Enum.sort(xs)
    pos = p * (length(sorted) - 1)
    lo = floor(pos)
    a = Enum.at(sorted, lo)
    b = Enum.at(sorted, min(lo + 1, length(sorted) - 1))
    a + (b - a) * (pos - lo)
  end

  @doc "The ranks of `xs`, from 1. Equal values get their average rank."
  def ranks(xs) do
    xs
    |> Enum.with_index()
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.reduce({%{}, 1}, fn group, {acc, next} ->
      size = length(group)
      rank = next + (size - 1) / 2
      {Enum.reduce(group, acc, fn {_, i}, acc -> Map.put(acc, i, rank) end), next + size}
    end)
    |> elem(0)
    |> then(fn by_index -> Enum.map(0..(length(xs) - 1)//1, &by_index[&1]) end)
  end

  @doc """
  The Spearman correlation of a list of `{x, y}`, as
  `%{rho, n, low, high}`. `rho` is nil when x or y has no variation. The
  interval is nil for fewer than 4 pairs.
  """
  def spearman(pairs) do
    n = length(pairs)
    {xs, ys} = Enum.unzip(pairs)
    rho = if n > 1, do: pearson(ranks(xs), ranks(ys))
    {low, high} = interval(rho, n)
    %{rho: rho, n: n, low: low, high: high}
  end

  defp interval(rho, n) when is_number(rho) and n > 3 do
    z = :math.atanh(max(min(rho, 0.999999), -0.999999))
    se = :math.sqrt(1.06 / (n - 3))
    {:math.tanh(z - 1.96 * se), :math.tanh(z + 1.96 * se)}
  end

  defp interval(_rho, _n), do: {nil, nil}

  defp pearson(xs, ys) do
    mx = mean(xs)
    my = mean(ys)
    sxy = Enum.zip_reduce(xs, ys, 0.0, fn x, y, acc -> acc + (x - mx) * (y - my) end)
    sxx = Enum.reduce(xs, 0.0, &(&2 + (&1 - mx) ** 2))
    syy = Enum.reduce(ys, 0.0, &(&2 + (&1 - my) ** 2))
    if sxx > 0 and syy > 0, do: sxy / :math.sqrt(sxx * syy)
  end

  @doc """
  The difference in differences: the change of the mean of the treated
  group from before to after, minus the same change of the comparison
  group. Nil when a group is empty.
  """
  def did(%{treated_before: tb, treated_after: ta, control_before: cb, control_after: ca}) do
    means = Enum.map([ta, tb, ca, cb], &mean/1)

    case means do
      [ta, tb, ca, cb] when is_number(ta) and is_number(tb) and is_number(ca) and is_number(cb) ->
        ta - tb - (ca - cb)

      _ ->
        nil
    end
  end

  @doc """
  Runs `fun` on `runs` bootstrap samples of `groups`, a map of lists. Each
  sample draws each list again with replacement, at its own size. The seed
  is fixed, so the same data gives the same results.
  """
  def resample(groups, runs, fun) do
    {results, _} =
      Enum.map_reduce(1..runs, :rand.seed_s(:exsss, {1, 2, 3}), fn _, state ->
        {sample, state} =
          Enum.reduce(groups, {%{}, state}, fn {key, values}, {acc, state} ->
            {drawn, state} = draw(List.to_tuple(values), length(values), state)
            {Map.put(acc, key, drawn), state}
          end)

        {fun.(sample), state}
      end)

    results
  end

  defp draw(_tuple, 0, state), do: {[], state}

  defp draw(tuple, size, state) do
    Enum.map_reduce(1..size, state, fn _, state ->
      {i, state} = :rand.uniform_s(size, state)
      {elem(tuple, i - 1), state}
    end)
  end

  @doc """
  The change from before to after within each team, averaged over the
  teams (see `team_means/1`). Nil without a team.
  """
  def team_shift(groups) do
    case team_means(groups) do
      {nil, nil} -> nil
      {before, later} -> later - before
    end
  end

  @doc """
  The mean before and the mean after of the teams in `groups`, a map of
  `{team, :before}` and `{team, :after}` to the values of each team, with
  values on both sides. Each team counts with the number of its values,
  so the team mix cannot move the difference of the two means.
  """
  def team_means(groups) do
    parts =
      for {{team, :before}, before} <- groups do
        later = Map.fetch!(groups, {team, :after})
        {length(before) + length(later), mean(before), mean(later)}
      end

    case Enum.sum_by(parts, &elem(&1, 0)) do
      0 ->
        {nil, nil}

      total ->
        {Enum.sum_by(parts, fn {w, b, _} -> w * b end) / total,
         Enum.sum_by(parts, fn {w, _, a} -> w * a end) / total}
    end
  end

  @doc """
  The estimate `fun` of `groups` (`did/1` or `team_shift/1`) with a 95%
  bootstrap interval over the values of each group: `%{effect, low, high}`.
  """
  def bootstrap(groups, fun, runs \\ 2000) do
    effect = fun.(groups)

    if is_nil(effect) do
      %{effect: nil, low: nil, high: nil}
    else
      estimates = groups |> resample(runs, fun) |> Enum.reject(&is_nil/1)
      %{effect: effect, low: quantile(estimates, 0.025), high: quantile(estimates, 0.975)}
    end
  end

  @doc """
  The local linear smoother of the points `{x, y}` at each x of `grid`.
  Each fit uses the nearest `span` share of the points, with tricube
  weights. A fit without spread in x is the weighted mean.
  """
  def loess(points, grid, span \\ 0.75) do
    n = length(points)
    q = max(ceil(span * n), 2) |> min(n)

    Enum.map(grid, fn x0 ->
      distances = Enum.map(points, fn {x, _} -> abs(x - x0) end)
      h = distances |> Enum.sort() |> Enum.at(q - 1)
      h = if h > 0, do: h * 1.000001, else: 1.0

      weighted =
        Enum.zip_with(points, distances, fn {x, y}, d ->
          u = d / h
          {x, y, if(u < 1, do: (1 - u ** 3) ** 3, else: 0.0)}
        end)

      fit(weighted, x0)
    end)
  end

  defp fit(weighted, x0) do
    sw = Enum.sum_by(weighted, &elem(&1, 2))

    if sw == 0 do
      nil
    else
      mx = Enum.sum_by(weighted, fn {x, _, w} -> w * x end) / sw
      my = Enum.sum_by(weighted, fn {_, y, w} -> w * y end) / sw
      sxx = Enum.sum_by(weighted, fn {x, _, w} -> w * (x - mx) ** 2 end)
      sxy = Enum.sum_by(weighted, fn {x, y, w} -> w * (x - mx) * (y - my) end)
      if sxx > 1.0e-12, do: my + sxy / sxx * (x0 - mx), else: my
    end
  end

  @doc """
  The smoother of `points` on `grid` with a 95% bootstrap band over the
  points: a list of `%{x, y, low, high}`.
  """
  def loess_band(points, grid, runs \\ 200) do
    line = loess(points, grid)
    fits = resample(%{p: points}, runs, &loess(&1.p, grid))

    grid
    |> Enum.with_index()
    |> Enum.zip(line)
    |> Enum.map(fn {{x, i}, y} ->
      at = fits |> Enum.map(&Enum.at(&1, i)) |> Enum.reject(&is_nil/1)
      %{x: x, y: y, low: quantile(at, 0.025), high: quantile(at, 0.975)}
    end)
  end

  @doc """
  The ratio of sums `sum(w * num) / sum(w * den)` over `{item, weight}`
  pairs, and its variance by the delta method, as `{ratio, variance}`. Nil
  when the weighted denominator is 0.
  """
  def ratio(group, num, den) do
    total = Enum.sum_by(group, fn {s, w} -> w * den.(s) end)

    if total > 0 do
      r = Enum.sum_by(group, fn {s, w} -> w * num.(s) end) / total
      var = Enum.sum_by(group, fn {s, w} -> w * w * (num.(s) - r * den.(s)) ** 2 end) / total ** 2
      {r, var}
    end
  end

  @doc """
  The ratio of `treated` against the ratio of `control` (`ratio/3`), as a
  share above (positive) or below the control value, with the interval at
  `z` standard errors. Nil when either ratio is unknown or the control
  ratio is 0.
  """
  def relative(treated, control, num, den, z) do
    with {rt, vt} <- ratio(treated, num, den),
         {rc, vc} when rc > 0 <- ratio(control, num, den) do
      d = rt / rc - 1
      se = :math.sqrt(vt / rc ** 2 + rt ** 2 * vc / rc ** 4)
      %{value: rt, comparison: rc, difference: d, low: d - z * se, high: d + z * se}
    else
      _ -> nil
    end
  end

  @doc """
  The share `sum(w * hits) / sum(w * trials)` of `treated` minus that of
  `control`, with the interval of Newcombe's method at `z`. Nil when a
  group has no trials.

  The Wilson interval of a group uses its effective count of trials,
  `sum(w * trials)^2 / sum(w^2 * trials)`. Weights that scale a small group
  up do not make its share more certain: with one weight for all items,
  the effective count is the count of trials.
  """
  def rate_difference(treated, control, hits, trials, z) do
    count = fn group, f -> Enum.sum_by(group, fn {s, w} -> w * f.(s) end) end
    effective = fn group, n -> n * n / Enum.sum_by(group, fn {s, w} -> w * w * trials.(s) end) end
    {nt, nc} = {count.(treated, trials), count.(control, trials)}

    if nt > 0 and nc > 0 do
      {pt, pc} = {count.(treated, hits) / nt, count.(control, hits) / nc}
      {lt, ut} = wilson(pt, effective.(treated, nt), z)
      {lc, uc} = wilson(pc, effective.(control, nc), z)
      d = pt - pc

      %{
        value: pt,
        comparison: pc,
        difference: d,
        low: d - :math.sqrt((pt - lt) ** 2 + (uc - pc) ** 2),
        high: d + :math.sqrt((ut - pt) ** 2 + (pc - lc) ** 2)
      }
    end
  end

  @doc "The Wilson score interval of a share `p` of `n` trials, at `z`."
  def wilson(p, n, z) do
    z2 = z * z
    center = (p + z2 / (2 * n)) / (1 + z2 / n)
    half = z * :math.sqrt(p * (1 - p) / n + z2 / (4 * n * n)) / (1 + z2 / n)
    {center - half, center + half}
  end
end
