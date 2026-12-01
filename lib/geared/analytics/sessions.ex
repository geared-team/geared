defmodule Geared.Analytics.Sessions do
  @moduledoc "The timeline of one session, for the session page."

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.{Analytics, Repo}
  alias Geared.Activity.{Event, MetricPoint, SessionFacts}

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
    rows = from(e in Event, where: e.session_id in ^ids and not is_nil(e.kind))

    # A row of another team or person hides the session, so a token holder
    # cannot open a foreign session by sending one row with its ID.
    visible? =
      Repo.exists?(access(rows, filters)) and not Repo.exists?(foreign(rows, filters))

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
        (e.kind == "tool_decision" and
           (fragment("?->>'decided_by' = 'user'", e.data) or
              fragment("?->>'decision' = 'reject'", e.data)))
    )
  end

  defp only(query, nil), do: query
  defp only(query, :failed), do: where(query, ^failed_or_approval())

  defp foreign(rows, filters) do
    team =
      case team_keys(filters) do
        nil ->
          dynamic(false)

        keys ->
          dynamic(
            [e],
            not is_nil(team_sql(e.attributes)) and
              fragment("lower(?)", team_sql(e.attributes)) not in ^keys
          )
      end

    person =
      if filters[:person],
        do:
          dynamic(
            [e],
            not is_nil(e.attributes["user.email"]) and
              e.attributes["user.email"] != ^filters.person
          ),
        else: dynamic(false)

    where(rows, ^dynamic(^team or ^person))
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
          cost: filter(sum(cost_sql(e.data)), e.kind == "request"),
          tokens: filter(sum(tokens_sql(e.data)), e.kind == "request"),
          estimated: filter(count(e.id), fragment("(?->>'cost_estimated')::boolean", e.data))
        }
      )
      |> Repo.one()

    # The running cost counts every event, also under the filter.
    running =
      from(e in base,
        select: %{
          id: e.id,
          time: e.time,
          kind: e.kind,
          data: e.data,
          source: e.source,
          total:
            over(sum(fragment("coalesce((?->>'cost_usd')::float, 0)", e.data)),
              order_by: [e.time, e.id]
            )
        }
      )

    events =
      from(e in subquery(running),
        order_by: [e.time, e.id],
        limit: ^limit,
        offset: ^offset,
        select: %{
          time: type(e.time, :utc_datetime_usec),
          kind: e.kind,
          data: e.data,
          source: e.source,
          total: e.total
        }
      )
      |> only(only)
      |> Repo.all()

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
        |> Map.merge(%{list: events, shown: shown, measures: measures, person: owner.person})
  end
end
