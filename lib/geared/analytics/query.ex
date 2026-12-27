defmodule Geared.Analytics.Query do
  @moduledoc """
  SQL pieces and filters that every analytics query shares.

  Queries read only the normalized columns: `kind` and `data` on events,
  `measure` on metric points. They have no branches for each agent.

  Only delta-temporality points are summed (the Claude Code and Codex
  default). Summing cumulative points would count the same usage many times.
  """

  import Ecto.Query
  alias Geared.Activity.SessionFacts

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

  defmacro team_sql(attrs), do: quote(do: fragment("?->>'team.name'", unquote(attrs)))

  @doc """
  The person of a row: `user.email`, else the account ID. Both agents send
  them in OpenTelemetry.
  """
  defmacro person_sql(attrs) do
    quote do
      fragment(
        "coalesce(?->>'user.email', ?->>'user.account_id', ?->>'user.id')",
        unquote(attrs),
        unquote(attrs),
        unquote(attrs)
      )
    end
  end

  @doc """
  Restricts a query to the filters: `since` and `until`, `teams` (`:all` or
  a list of team names), and `agent` and `person` (nil for all).

  `Geared.Accounts.analytics_filters/3` makes the `teams`, `person` and
  `agent` filters from the scope of the request. `teams` is required, so a
  caller that forgets it fails instead of reading every team.
  """
  def scope(query, filters) do
    query
    |> where([r], r.time >= ^filters.since and r.time < ^filters.until)
    |> access(filters)
  end

  # Check the root and its threads together, even outside the selected period.
  # Facts survive pruning. The raw rows can still name a second email that
  # the maximum in the facts lost, or an email sent only with a metric.
  def conflicting_sessions_sql(candidates, person) do
    """
    WITH roots AS (
      SELECT DISTINCT coalesce(f.root, c.session_id) AS root
      FROM (#{candidates}) c LEFT JOIN session_facts f USING (session_id)
    ), family AS (
      SELECT root, root AS session_id FROM roots
      UNION
      SELECT root, session_id FROM session_facts JOIN roots USING (root)
    ), owners AS (
      SELECT session_id, coalesce(otel_person, person) AS owner FROM session_facts
      WHERE session_id = ANY(ARRAY(SELECT session_id FROM family))
      UNION ALL
      SELECT session_id, attributes->>'user.email' FROM events
      WHERE session_id = ANY(ARRAY(SELECT session_id FROM family))
      UNION ALL
      SELECT session_id, attributes->>'user.email' FROM metric_points
      WHERE session_id = ANY(ARRAY(SELECT session_id FROM family))
    )
    SELECT session_id FROM family WHERE root IN (
      SELECT root FROM family JOIN owners USING (session_id) WHERE owner <> #{person}
      UNION ALL
      SELECT root FROM family JOIN pruned_session_owners USING (session_id)
      WHERE email_digest IS DISTINCT FROM sha256(convert_to(#{person}::text, 'UTF8'))
    )
    """
  end

  @doc "Restricts a query to the `teams`, `agent` and `person` filters, at any time."
  def access(query, filters) do
    query
    |> then(fn q ->
      case team_keys(filters) do
        nil -> q
        keys -> where(q, [r], fragment("lower(?->>'team.name')", r.attributes) in ^keys)
      end
    end)
    |> then(fn q -> if filters[:agent], do: where(q, [r], r.agent == ^filters.agent), else: q end)
    |> then(fn q ->
      if filters[:person], do: where(q, [r], person_sql(r.attributes) == ^filters.person), else: q
    end)
  end

  @doc """
  Filters rows by the person of each session. The OpenTelemetry person takes precedence over the hook person.
  """
  def person_sessions(query, filters) do
    case filters[:person] do
      nil ->
        query

      person ->
        sessions =
          from(f in SessionFacts,
            group_by: f.session_id,
            having: coalesce(max(f.otel_person), max(f.person)) == ^person,
            select: f.session_id
          )

        where(query, [r], r.session_id in subquery(sessions))
    end
  end

  @doc """
  The team names of the `teams` filter in lower case, or nil for `:all`.
  Team names that differ only in case are one team, so every query compares
  `lower(team)` with these keys. The events have an index on the lower team
  name.
  """
  def team_keys(%{teams: :all}), do: nil
  def team_keys(%{teams: teams}), do: Enum.map(teams, &String.downcase/1)

  @doc "Whether the `teams` filter lets in a row of `team` (nil when the row has no team)."
  def team_allowed?(%{teams: :all}, _team), do: true

  def team_allowed?(filters, team),
    do: is_binary(team) and String.downcase(team) in team_keys(filters)

  @doc """
  SQL for the display name of each team, one row for each lower name
  (`team_key`, `team_name`). The display name is the name of the team that
  an admin made (`Geared.Accounts.Team`), else the spelling on the most
  session facts. So the team list and the breakdowns show one name for the
  team names that differ only in case.
  """
  def team_names_sql do
    {sql, []} = Geared.Repo.to_sql(:all, display_names())
    sql
  end

  defp display_names do
    spellings =
      from f in SessionFacts,
        where: not is_nil(f.team),
        group_by: f.team,
        select: %{team: f.team, n: count()}

    from s in subquery(spellings),
      left_join: t in Geared.Accounts.Team,
      on: fragment("lower(?)", t.name) == fragment("lower(?)", s.team),
      group_by: fragment("lower(?)", s.team),
      select: %{
        team_key: selected_as(fragment("lower(?)", s.team), :team_key),
        team_name:
          selected_as(
            coalesce(
              max(t.name),
              fragment("(array_agg(? ORDER BY ? DESC, ?))[1]", s.team, s.n, s.team)
            ),
            :team_name
          )
      }
  end

  @doc """
  The display names of `team_names_sql/0` as a map from the lower name. The
  query reads all session facts (about 10 ms on 72,000 rows), so a page
  reads it once: `GearedWeb.Access` puts the map in the filters as
  `team_names`, and every query of the page takes it from there.
  """
  def team_names(filters \\ %{}),
    do:
      Map.get_lazy(filters, :team_names, fn ->
        Map.new(Geared.Repo.all(display_names()), &{&1.team_key, &1.team_name})
      end)

  @doc """
  SQL that joins `team_names` on the team in `column`. The names come from
  the parameters `$n` and `$n + 1`, the lists of `team_name_params/1`.
  """
  def team_name_join(column, n),
    do:
      "LEFT JOIN unnest($#{n}::text[], $#{n + 1}::text[]) team_names(team_key, team_name) ON team_names.team_key = lower(#{column})"

  @doc "The two parameters of `team_name_join/2`: the lower names and the display names."
  def team_name_params(filters) do
    names = team_names(filters)
    [Map.keys(names), Map.values(names)]
  end

  @doc "The display name of the team in `column`, with `team_name_join/2`."
  def team_name_sql(column), do: "coalesce(team_names.team_name, #{column})"

  @doc "A function that gives the display name of a team, as `team_name_sql/1` does."
  def team_namer(filters) do
    names = team_names(filters)

    fn
      nil -> nil
      team -> Map.get(names, String.downcase(team), team)
    end
  end

  @doc "Postgres returns sums of integers as decimals."
  def to_number(%Decimal{} = d), do: Decimal.to_integer(d)
  def to_number(nil), do: 0
  def to_number(n), do: n

  @doc """
  Restricts a query of events to the sessions `ids`, at any time. No row of
  a session is older than the first time of the session in
  `Geared.Activity.SessionFacts`, so Postgres reads the rows of the kind
  from the first time of these sessions on, not from the start of the data.

  The time is a parameter, not a subquery, so the planner knows the size of
  the range. Without facts it is nil, and no row matches.
  """
  def of_sessions(query, ids) do
    ids = Enum.uniq(ids)

    first =
      Geared.Repo.one(
        from(f in SessionFacts, where: f.session_id in ^ids, select: min(f.first_at))
      )

    where(
      query,
      [r],
      r.session_id in ^ids and fragment("? >= ?", r.time, type(^first, :utc_datetime_usec))
    )
  end

  @doc """
  The cost of each session, with its subagent threads, from the rollups,
  as a map. A session without priced requests (Codex without a price) is
  not in the map.
  """
  def session_costs(ids), do: Geared.Rollups.session_costs(Enum.uniq(ids))

  @doc """
  Splits the cost of each session evenly across the keys that it is paired
  with, for example pull requests or repositories. `pairs` is a list of
  `{session_id, key}`. The sum over all keys is the cost of the paired
  sessions, and never more. A key without a priced session gets nil.
  """
  def split_cost(pairs, session_costs) do
    pairs = Enum.uniq(pairs)
    per_session = Enum.frequencies_by(pairs, &elem(&1, 0))

    pairs
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> Map.new(fn {key, sessions} ->
      shares = for s <- sessions, c = session_costs[s], do: c / per_session[s]
      {key, if(shares == [], do: nil, else: Enum.sum(shares))}
    end)
  end
end
