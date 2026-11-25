defmodule Geared.Analytics.Query do
  @moduledoc """
  SQL pieces and filters that every analytics query shares.

  Queries read only the normalized columns: `kind` and `data` on events,
  `measure` on metric points. They have no branches for each agent.

  Only delta-temporality points are summed (the Claude Code and Codex
  default). Summing cumulative points would count the same usage many times.
  """

  import Ecto.Query
  alias Geared.Activity.Event

  @doc "The OTLP delta temporality, as a literal for queries."
  defmacro delta, do: 1

  defmacro tokens_sql(data) do
    quote do
      fragment(
        "coalesce((?->>'input_tokens')::bigint, 0) + coalesce((?->>'output_tokens')::bigint, 0) + coalesce((?->>'cache_read_tokens')::bigint, 0) + coalesce((?->>'cache_creation_tokens')::bigint, 0)",
        unquote(data),
        unquote(data),
        unquote(data),
        unquote(data)
      )
    end
  end

  defmacro cost_sql(data), do: quote(do: fragment("(?->>'cost_usd')::float", unquote(data)))
  defmacro team_sql(attrs), do: quote(do: fragment("?->>'team.name'", unquote(attrs)))

  @doc "Model request events inside the filters."
  def requests(filters), do: from(e in Event, where: e.kind == "request") |> scope(filters)

  @doc "Restricts a query to the filters: `since`, `until`, `team` and `agent` (nil for all)."
  def scope(query, filters) do
    query
    |> where([r], r.time >= ^filters.since and r.time < ^filters.until)
    |> then(fn q ->
      if filters[:team], do: where(q, [r], team_sql(r.attributes) == ^filters.team), else: q
    end)
    |> then(fn q -> if filters[:agent], do: where(q, [r], r.agent == ^filters.agent), else: q end)
  end

  @doc "Postgres returns sums of integers as decimals."
  def to_number(%Decimal{} = d), do: Decimal.to_integer(d)
  def to_number(nil), do: 0
  def to_number(n), do: n
end
