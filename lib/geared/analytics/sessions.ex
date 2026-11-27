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

  Returns nil when no row of the session is inside the `teams` and `person`
  filters. A visible session shows all its rows, also hook rows that have
  no team or person.
  """
  def session(session_id, filters, limit \\ 500, offset \\ 0) do
    rows = from(e in Event, where: e.session_id == ^session_id and not is_nil(e.kind))

    # A row of another team or person hides the session, so a token holder
    # cannot open a foreign session by sending one row with its ID.
    visible? =
      Repo.exists?(access(rows, filters)) and not Repo.exists?(foreign(rows, filters))

    if visible?, do: timeline(session_id, limit, offset)
  end

  defp foreign(rows, filters) do
    team =
      if filters.teams == :all,
        do: dynamic(false),
        else:
          dynamic(
            [e],
            not is_nil(team_sql(e.attributes)) and team_sql(e.attributes) not in ^filters.teams
          )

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

  defp timeline(session_id, limit, offset) do
    tz = Analytics.timezone()
    base = from(e in Event, where: e.session_id == ^session_id and not is_nil(e.kind))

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

    events =
      from(e in base,
        order_by: [e.time, e.id],
        limit: ^limit,
        offset: ^offset,
        select: %{time: e.time, kind: e.kind, data: e.data, source: e.source}
      )
      |> Repo.all()

    measures =
      from(p in MetricPoint,
        where: p.session_id == ^session_id and not is_nil(p.measure) and p.temporality == delta(),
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
        |> Map.merge(%{list: events, measures: measures, person: owner.person})
  end

  @doc "The cost of the first `offset` events of a session, in time order."
  def session_cost_before(session_id, offset) do
    first =
      from(e in Event,
        where: e.session_id == ^session_id and not is_nil(e.kind),
        order_by: [e.time, e.id],
        limit: ^offset,
        select: %{cost: cost_sql(e.data)}
      )

    from(f in subquery(first), select: coalesce(sum(f.cost), 0.0)) |> Repo.one()
  end
end
