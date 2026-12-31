defmodule Geared.Analytics.Sessions do
  @moduledoc "The timeline of one session, for the session page."

  import Ecto.Query
  import Geared.Analytics.Fragments, only: [delta: 0, team_sql: 1, tokens_sql: 1]
  import Geared.Analytics.Query
  alias Geared.{Analytics, Repo}
  alias Geared.Activity.{Event, MetricPoint, Prices, SessionFacts}

  def latest_personal_id(%{person: nil}), do: nil

  def latest_personal_id(filters) do
    latest =
      Event
      |> scope(filters)
      |> where([e], not is_nil(e.kind) and not is_nil(e.session_id))
      |> order_by([e], desc: e.time, desc: e.id)
      |> limit(1)
      |> select([e], e.session_id)

    id =
      Repo.one(
        from e in subquery(latest),
          left_join: f in SessionFacts,
          on: f.session_id == e.session_id,
          group_by: e.session_id,
          select: coalesce(max(f.root), e.session_id)
      )

    if id && !conflicting_person?(id, filters.person), do: id
  end

  @doc """
  One session: its normalized events in time order, a summary and its
  measures. The person and the team of the summary follow the rule of the
  rollups: the OpenTelemetry value first, then any row of the session. `limit` caps the events, because an imported session can have
  thousands.

  Each event has `total`, the running cost of the session up to it. With
  `only` set to `:failed`, the list has only the failed calls and the
  approvals (`failed_or_approval/0`), and `shown` counts them. Without it,
  `shown` counts all events.

  Returns nil when no row of the session is inside the `teams` and `person`
  filters. A visible session shows all its rows, also hook rows that have
  no team or person.
  """
  def session(session_id, filters, limit \\ 500, offset \\ 0, only \\ nil) do
    ids = ids(session_id)
    rows = from(e in Event, where: e.session_id in ^ids)

    # A row of another team or person hides the session, so a token holder
    # cannot open a foreign session by sending one row with its ID.
    visible? =
      Repo.exists?(access(where(rows, [e], not is_nil(e.kind)), filters)) and
        not Repo.exists?(foreign_team(rows, filters)) and
        not conflicting_person?(session_id, filters[:person])

    if visible?, do: timeline(session_id, ids, limit, offset, only)
  end

  # The session and its Codex subagent threads (`root` of
  # `Geared.Activity.SessionFacts`): a thread belongs to its main session,
  # as in the sessions list and the drills.
  defp ids(session_id) do
    threads = Repo.all(from f in SessionFacts, where: f.root == ^session_id, select: f.session_id)
    [session_id | threads]
  end

  # The failed calls and the approvals: a failed tool call, an API error, a
  # permission that a person decided (as `by_user` on the permissions
  # page), and a rejected permission.
  defp failed_or_approval do
    dynamic(
      [e],
      (e.kind == "tool_result" and fragment("(?->>'success')::boolean = false", e.data)) or
        e.kind == "api_error" or
        (e.kind == "turn_end" and e.data["status"] == "failed") or
        (e.kind == "tool_decision" and
           (fragment("?->>'decided_by' = 'user'", e.data) or
              fragment("?->>'decision' = 'reject'", e.data)))
    )
  end

  defp only(query, nil), do: query
  defp only(query, :failed), do: where(query, ^failed_or_approval())

  defp conflicting_person?(_session_id, nil), do: false

  defp conflicting_person?(session_id, person) do
    conflicts = conflicting_sessions_sql("SELECT $1::text AS session_id", "$2")
    Repo.query!("SELECT EXISTS (#{conflicts})", [session_id, person]).rows == [[true]]
  end

  defp foreign_team(rows, filters) do
    case team_keys(filters) do
      nil -> where(rows, false)
      keys -> where(rows, [e], fragment("lower(?)", team_sql(e.attributes)) not in ^keys)
    end
  end

  # The command of a permission decision, as in the permissions page
  # (`Geared.Rollups`): its own, else the command of the tool call with the
  # same call ID. Other events have none.
  defp tool_command do
    from t in Event,
      where: t.kind == "tool_result" and t.session_id == parent_as(:event).session_id,
      where:
        fragment("?->>'call_id'", t.data) == fragment("?->>'call_id'", parent_as(:event).data),
      select: max(fragment("?->>'command'", t.data))
  end

  defp timeline(session_id, ids, limit, offset, only) do
    tz = Analytics.timezone()
    # A configuration event with no parts says nothing, so the page, its
    # counts and its pages leave it out.
    base =
      from(e in Event,
        where:
          e.session_id in ^ids and not is_nil(e.kind) and
            not (e.kind == "session_config" and
                   fragment("coalesce(?->'parts', '{}'::jsonb) = '{}'::jsonb", e.data))
      )

    summary =
      from(e in base,
        select: %{
          agent: max(e.agent),
          team: max(team_sql(e.attributes)),
          project: max(fragment("?->>'project'", e.attributes)),
          branch: max(fragment("?->>'git.branch'", e.attributes)),
          started: min(e.time),
          started_local:
            type(
              fragment("((min(?) AT TIME ZONE 'UTC') AT TIME ZONE ?)", e.time, ^tz),
              :naive_datetime_usec
            ),
          ended: max(e.time),
          events: count(e.id),
          requests: filter(count(e.id), e.kind == "request"),
          subagents: filter(count(e.id), e.kind == "subagent_start"),
          commits: filter(count(e.id), e.kind == "commit"),
          tokens: filter(sum(tokens_sql(e.data)), e.kind == "request")
        }
      )
      |> Repo.one()

    costs = costs(ids)

    events =
      from(e in base,
        as: :event,
        order_by: [e.time, e.id],
        limit: ^limit,
        offset: ^offset,
        select: %{
          id: e.id,
          time: type(e.time, :utc_datetime_usec),
          kind: e.kind,
          data: e.data,
          source: e.source,
          command:
            fragment(
              "CASE WHEN ? THEN ? END",
              e.kind == "tool_decision",
              coalesce(fragment("?->>'command'", e.data), subquery(tool_command()))
            )
        }
      )
      |> only(only)
      |> Repo.all()
      |> Enum.map(fn e -> e |> Map.delete(:id) |> Map.put(:total, costs.totals[e.id] || 0.0) end)

    shown = if only, do: base |> only(only) |> Repo.aggregate(:count), else: summary.events

    measures =
      from(p in MetricPoint,
        where: p.session_id in ^ids and not is_nil(p.measure) and p.temporality == delta(),
        group_by: p.measure,
        select: {p.measure, sum(p.value)}
      )
      |> Repo.all()
      |> Map.new()

    owner =
      from(f in SessionFacts,
        where: f.session_id == ^session_id,
        select: %{
          person: coalesce(max(f.otel_person), max(f.person)),
          team: coalesce(max(f.otel_team), max(f.team))
        }
      )
      |> Repo.one()

    if summary.events == 0,
      do: nil,
      else:
        %{summary | tokens: to_number(summary.tokens), team: owner.team || summary.team}
        |> Map.merge(%{
          devices: Geared.Activity.SessionDevices.for_session(ids),
          cost: costs.cost,
          estimated: costs.estimated,
          list: events,
          shown: shown,
          measures: measures,
          person: owner.person
        })
  end

  # The cost of the requests of the sessions `ids` by the cost rule of
  # `Geared.Activity.Prices`: the `cost` (nil without a priced request), the
  # number of `estimated` requests, and the running cost at each event
  # (`totals`, by event ID).
  defp costs(ids) do
    %{rows: rows} =
      Repo.query!(
        """
        WITH e AS (SELECT id, time, kind, data, attributes, agent FROM events WHERE session_id = ANY($1) AND kind IS NOT NULL),
        pr AS (#{Prices.sql()}),
        c AS (
          SELECT e.id, e.time,
            CASE WHEN e.kind = 'request' THEN #{Prices.cost_sql("e", "pr")} END AS cost,
            e.kind = 'request' AND #{Prices.estimated_sql("e", "pr")} AS estimated
          FROM e #{Prices.join_sql("e", "pr")}
        )
        SELECT id, cost, estimated, sum(coalesce(cost, 0)) OVER (ORDER BY time, id) FROM c
        """,
        [ids]
      )

    priced = for [_, c, _, _] <- rows, c, do: c

    %{
      cost: if(priced != [], do: Enum.sum(priced)),
      estimated: Enum.count(rows, fn [_, _, est, _] -> est end),
      totals: Map.new(rows, fn [id, _, _, total] -> {id, total} end)
    }
  end
end
