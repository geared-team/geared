defmodule Geared.Analytics.Query do
  @moduledoc """
  SQL pieces and filters that every analytics query shares.

  Queries read only the normalized columns: `kind` and `data` on events,
  `measure` on metric points. They have no branches for each agent.

  Only delta-temporality points are summed (the Claude Code and Codex
  default). Summing cumulative points would count the same usage many times.
  """

  import Ecto.Query
  alias Geared.Activity.{Event, SessionFacts}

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

  @doc "Model request events inside the filters."
  def requests(filters), do: from(e in Event, where: e.kind == "request") |> scope(filters)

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

  @doc "Restricts a query to the `teams`, `agent` and `person` filters, at any time."
  def access(query, filters) do
    query
    |> then(fn q ->
      if filters.teams == :all,
        do: q,
        else: where(q, [r], team_sql(r.attributes) in ^filters.teams)
    end)
    |> then(fn q -> if filters[:agent], do: where(q, [r], r.agent == ^filters.agent), else: q end)
    |> then(fn q ->
      if filters[:person], do: where(q, [r], person_sql(r.attributes) == ^filters.person), else: q
    end)
  end

  @doc """
  Restricts rows that carry no person, such as hook rows, to the sessions of
  the person in the filters. The person of a session comes from its
  OpenTelemetry rows. Without a person filter, the query does not change.
  """
  def person_sessions(query, filters) do
    case filters[:person] do
      nil ->
        query

      person ->
        sessions =
          from(e in Event,
            where: e.source == "otel" and person_sql(e.attributes) == ^person,
            distinct: true,
            select: e.session_id
          )

        where(query, [r], r.session_id in subquery(sessions))
    end
  end

  @doc """
  The subagent threads that have their own session ID, as
  `%{thread, root, type}`.

  A subagent belongs to the session of its main thread. Claude Code sends
  the rows of a subagent with the session ID of the main thread, so it has
  no thread here. Codex sends the OpenTelemetry rows of a subagent thread
  with the thread ID as the session ID, and no link to the main thread. Its
  `SubagentStart` and `SubagentStop` hooks send the session of the main
  thread, the thread ID as `agent_id` and the role as `agent_type`. The
  hook marks these rows with `own_session`, so they give the link. A thread
  is a session of its own until its first such row.

  Only the rows from one day before `since` to one day after `until` count,
  so the query does not read the rows of all time. A thread that runs for
  more than a day around the window can count as a session of its own.
  """
  def threads(filters) do
    from(e in Event,
      where:
        e.kind in ["subagent_start", "subagent_stop"] and
          e.time >= ^DateTime.add(filters.since, -86_400) and
          e.time < ^DateTime.add(filters.until, 86_400) and
          not is_nil(fragment("?->>'own_session'", e.data)),
      distinct: fragment("?->>'agent_id'", e.data),
      select: %{
        thread: fragment("?->>'agent_id'", e.data),
        root: e.session_id,
        type: fragment("?->>'agent_type'", e.data)
      }
    )
  end

  @doc """
  The session that a row belongs to: its main session when it is a subagent
  thread. `thread` is a left join of `threads/1` on the session ID.
  """
  defmacro root_sql(session_id, thread) do
    quote do: coalesce(unquote(thread).root, unquote(session_id))
  end

  @doc "Whether the `teams` filter lets in a row of `team` (nil when the row has no team)."
  def team_allowed?(%{teams: :all}, _team), do: true
  def team_allowed?(%{teams: teams}, team), do: team in teams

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
  The cost of each session, from its request events, as a map. A session
  without priced requests (Codex) is not in the map.
  """
  def session_costs(ids) do
    from(e in Event,
      where: e.kind == "request",
      group_by: e.session_id,
      having: not is_nil(sum(cost_sql(e.data))),
      select: {e.session_id, sum(cost_sql(e.data))}
    )
    |> of_sessions(ids)
    |> Geared.Repo.all()
    |> Map.new()
  end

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
