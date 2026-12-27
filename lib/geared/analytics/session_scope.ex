defmodule Geared.Analytics.SessionScope do
  @moduledoc "Applies analytics access filters to the merged facts of the selected sessions."

  import Ecto.Query
  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.Query

  def merged_facts(source) do
    ids = from c in source, select: c.session_id

    SessionFacts.merged()
    |> where([f], f.session_id in subquery(ids))
    |> select_merge([f], %{person: max(f.person), root: max(f.root)})
  end

  def join_facts(candidates, filters) do
    query =
      from(c in "candidates",
        join: f in subquery(merged_facts("candidates")),
        on: f.session_id == c.session_id
      )
      |> with_cte("candidates", as: ^candidates, materialized: true)

    teams = Query.team_keys(filters)

    query =
      if teams,
        do: where(query, [_, f], fragment("lower(?)", coalesce(f.otel_team, f.team)) in ^teams),
        else: query

    query =
      if filters[:person],
        do: where(query, [_, f], coalesce(f.otel_person, f.person) == ^filters.person),
        else: query

    if filters[:agent], do: where(query, [_, f], f.agent == ^filters.agent), else: query
  end
end
