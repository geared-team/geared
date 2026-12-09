defmodule Geared.Analytics.CostLines do
  @moduledoc """
  The spend as cost lines, for a spreadsheet pivot: the "Cost lines" CSV
  and the "By month" table of the spend page read them here.

  The lines come from the model requests (`session_hour_models`), so they
  add up to the spend of the page (`Geared.Analytics.headline/1`) for the
  same filters. A line has a local day (or month), a person, team, agent,
  model and repository, and a token type with its tokens and cost:

  - The cost of a request is split by token type in proportion to the list
    price of each type (`Geared.Rollups`). A model without a list price
    keeps its cost whole, on the token type "not split", with no tokens.
    Its tokens are on the other token types.
  - The repository of a session follows the rule of the delivery page
    (`Geared.Analytics.Delivery.session_repo_pairs/1`). The cost and the
    tokens of a session with two repositories are split evenly across
    them, so the tokens of such a line can be a fraction, which the CSV
    rounds. A session without a repository has none.
  - The issue key of a session comes from its agent pull requests
    (`Geared.Analytics.Outcomes.session_issues/1`), split in the same
    way. This is the cost of the requests in the window, not the whole
    cost of the sessions, as in the issue table of the spend page.
  - A line has the cost split to it, or no cost (nil), never zero: a
    line without a priced request, and the token types of a model without
    a list price, whose cost is on "not split".
  - Days and months are in the dashboard time zone. The rollups have UTC
    hours, so in a time zone with a half hour offset a request near
    midnight can count on the next or previous day.
  """

  alias Geared.Analytics
  alias Geared.Analytics.{Delivery, Outcomes}
  alias Geared.{Repo, Rollups}

  @types [
    {"input", :input_tokens, :split_input},
    {"cache read", :cache_read_tokens, :split_cache_read},
    {"cache write", :cache_creation_tokens, :split_cache_write},
    {"output", :output_tokens, :split_output}
  ]

  @dims %{
    "person" => "r.person",
    "team" => "r.team",
    "agent" => "r.agent",
    "model" => "r.model",
    "repo" => "k.key",
    "issue" => "k.key"
  }

  @doc """
  The cost lines of the filters: maps with `day`, `person`, `team`,
  `agent`, `model`, `repo`, `type`, `tokens` and `cost`, by day and in
  the order of the keys. A token type without tokens or cost has no line.
  """
  def lines(filters) do
    filters
    |> grouped("day", ~w(person team agent model repo))
    |> Enum.flat_map(fn g ->
      key = Map.take(g, ~w(person team agent model repo)a) |> Map.put(:day, g.bucket)

      typed =
        for {type, tokens, split} <- @types,
            line =
              Map.merge(key, %{type: type, tokens: round(g[tokens]), cost: positive(g[split])}),
            line.tokens > 0 or line.cost != nil,
            do: line

      unsplit =
        if g.unpriced > 0,
          do: [Map.merge(key, %{type: "not split", tokens: nil, cost: g.unpriced})],
          else: []

      typed ++ unsplit
    end)
  end

  @doc """
  The cost of each month and value of `dim` (person, team, agent, model,
  repo or issue) in the last 12 local months to `until` of the filters,
  the month of `until` included. The `since` of the filters does not
  count. Returns `%{months, rows, total}`:

  - `months`: the first local day of each month with a model request, the
    oldest first.
  - `rows`: one map for each value, with `name` (nil for the cost without
    a value), `costs` by month and `total`, the highest total first and
    the nil name last.
  - `total`: the sum of the rows (`add/2`): the cost of each month, which
    is the spend of the month, and of the 12 months.

  A month without a priced request of a value has no cost there (nil).
  """
  def by_month(filters, dim) when is_map_key(@dims, dim) do
    %{rows: [[since]]} =
      Repo.query!(
        "SELECT (date_trunc('month', $1::timestamptz AT TIME ZONE $2) - interval '11 months') AT TIME ZONE $2",
        [filters.until, Analytics.timezone()]
      )

    groups = grouped(%{filters | since: since}, "month", [dim])
    key = String.to_atom(dim)
    months = groups |> Enum.map(& &1.bucket) |> Enum.uniq() |> Enum.sort(Date)

    rows =
      for {name, gs} <- Enum.group_by(groups, & &1[key]) do
        costs = for g <- gs, c = cost(g), into: %{}, do: {g.bucket, c}
        %{name: name, costs: costs, total: sum(Map.values(costs))}
      end
      |> Enum.sort_by(&{is_nil(&1.name), -(&1.total || 0), &1.name})

    %{months: months, rows: rows, total: add(rows, months)}
  end

  @doc """
  The sum of rows of `by_month/2` in `months`, as `%{costs, total}`: the
  cost of each month and of all months. A month where no row has a cost
  is not in `costs`, and `total` is nil when no month has a cost.
  """
  def add(rows, months) do
    costs = for m <- months, c = sum(for(r <- rows, c = r.costs[m], do: c)), into: %{}, do: {m, c}
    %{costs: costs, total: sum(Map.values(costs))}
  end

  defp positive(cost) when cost > 0, do: cost
  defp positive(_cost), do: nil

  defp cost(%{priced: nil}), do: nil

  defp cost(g),
    do: Enum.sum_by(@types, fn {_, _, split} -> g[split] end) + g.unpriced

  defp sum([]), do: nil
  defp sum(values), do: Enum.sum(values)

  # The request rows of the filters by local `bucket` and `dims`, with the
  # sums of the tokens and the split cost of each token type. A dimension
  # with pairs (repository, issue) shares each session out evenly across
  # its values. `priced` is nil without a priced request.
  defp grouped(filters, bucket, dims) do
    pairs = pairs(filters, Enum.find(dims, &(&1 in ~w(repo issue))))
    {ids, keys} = Enum.unzip(pairs)
    share = "coalesce(k.share, 1::float8)"
    group = Enum.map(dims, &"#{@dims[&1]} AS #{&1}")

    sums =
      Enum.flat_map(@types, fn {_, tokens, split} ->
        ["sum(r.#{tokens} * #{share}) AS #{tokens}", "sum(r.#{split} * #{share}) AS #{split}"]
      end)

    Rollups.all(
      "session_hour_models",
      filters,
      """
      SELECT date_trunc('#{bucket}', (r.hour AT TIME ZONE 'UTC') AT TIME ZONE $11)::date AS bucket,
        #{Enum.join(group ++ sums, ", ")},
        sum(r.unpriced * #{share}) AS unpriced,
        nullif(sum(r.priced), 0) AS priced
      FROM rows r
      LEFT JOIN (
        SELECT root, key, 1::float8 / count(*) OVER (PARTITION BY root) AS share
        FROM unnest($9::text[], $10::text[]) AS p(root, key)
      ) k ON k.root = r.root
      GROUP BY #{Enum.join(1..(length(dims) + 1), ", ")}
      ORDER BY #{Enum.join(1..(length(dims) + 1), ", ")}
      """,
      [ids, keys, Analytics.timezone()]
    )
  end

  defp pairs(_filters, nil), do: []

  defp pairs(filters, dim) do
    roots =
      Rollups.all("session_hour_models", filters, "SELECT DISTINCT root FROM rows")
      |> Enum.map(& &1.root)

    pairs =
      if dim == "repo",
        do: Delivery.session_repo_pairs(roots),
        else: for(i <- Outcomes.session_issues(roots), do: {i.session_id, i.key})

    Enum.uniq(pairs)
  end
end
