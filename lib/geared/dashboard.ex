defmodule Geared.Dashboard do
  @moduledoc """
  Aggregates for the dashboard.

  Queries read only the normalized columns: `kind` and `data` on events,
  `measure` on metric points. They have no branches for each agent.

  Only delta-temporality points are summed (the Claude Code and Codex
  default). Summing cumulative points would count the same usage many times.
  """

  import Ecto.Query
  alias Geared.Repo
  alias Geared.Telemetry.{Event, MetricPoint}

  @delta 1

  defmacrop tokens_sql(data) do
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

  defmacrop cost_sql(data), do: quote(do: fragment("(?->>'cost_usd')::float", unquote(data)))
  defmacrop team_sql(attrs), do: quote(do: fragment("?->>'team.name'", unquote(attrs)))

  @doc """
  Filters: `since` and `until` (DateTime), `team` and `agent` (nil for all).
  """
  def summary(filters) do
    requests = requests(filters)

    %{
      headline: headline(filters),
      cost_by_team: cost_by_team(requests),
      models: models(filters),
      tokens: tokens(filters),
      measures: measures(filters),
      tool_results: tool_results(filters),
      api_errors: count_kind(filters, "api_error"),
      top_sessions: top_sessions(filters),
      recent_sessions: recent_sessions(filters)
    }
  end

  @doc "Headline numbers for one window. The dashboard compares two windows."
  def headline(filters) do
    measures = measures(filters)

    %{
      sessions: sessions(filters),
      cost: requests(filters) |> select([e], coalesce(sum(cost_sql(e.data)), 0.0)) |> Repo.one(),
      estimated_cost:
        requests(filters)
        |> where([e], fragment("(?->>'cost_estimated')::boolean", e.data))
        |> select([e], coalesce(sum(cost_sql(e.data)), 0.0))
        |> Repo.one(),
      tokens: tokens(filters) |> Map.values() |> Enum.sum(),
      agent_seconds: measures["agent_seconds"] || 0.0,
      human_seconds: measures["human_seconds"] || 0.0,
      commits: measures["commits"] || 0.0,
      pull_requests: measures["pull_requests"] || 0.0
    }
  end

  @doc """
  Sessions, tokens and cost for each time bucket and agent. Times are stored
  as UTC timestamps without a zone, so the query marks them as UTC before it
  converts them to the dashboard time zone. Buckets with no
  data are included, so every series has the same length.
  """
  def series(filters, bucket) when bucket in ["hour", "day", "week"] do
    tz = timezone()

    rows =
      from(e in Event,
        where: not is_nil(e.kind),
        group_by: [selected_as(:bucket), e.agent],
        select: %{
          bucket:
            selected_as(
              type(
                fragment(
                  "date_trunc(?, (? AT TIME ZONE 'UTC') AT TIME ZONE ?)",
                  ^bucket,
                  e.time,
                  ^tz
                ),
                :naive_datetime_usec
              ),
              :bucket
            ),
          agent: e.agent,
          sessions: count(e.session_id, :distinct),
          tokens: filter(sum(tokens_sql(e.data)), e.kind == "request"),
          cost: filter(sum(cost_sql(e.data)), e.kind == "request")
        }
      )
      |> scope(filters)
      |> Repo.all()
      |> Enum.map(&%{&1 | tokens: to_number(&1.tokens)})

    %{buckets: buckets(filters, bucket), rows: rows}
  end

  @doc """
  One session: its normalized events in time order, a summary and its
  measures. `limit` caps the events, because an imported session can have
  thousands.
  """
  def session(session_id, limit \\ 500, offset \\ 0) do
    tz = timezone()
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
        where: p.session_id == ^session_id and not is_nil(p.measure) and p.temporality == @delta,
        group_by: p.measure,
        select: {p.measure, sum(p.value)}
      )
      |> Repo.all()
      |> Map.new()

    if summary.events == 0,
      do: nil,
      else:
        %{summary | tokens: to_number(summary.tokens)}
        |> Map.merge(%{list: events, measures: measures})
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

  @doc """
  Permission decisions grouped by agent, tool and command prefix. The
  command comes from the tool call with the same call ID, when the agent
  sent one.
  """
  def permissions(filters) do
    # Codex can send two tool results for one call, and an exporter can send a
    # batch twice. One command for each call keeps every decision counted once.
    commands =
      from(r in Event,
        where: r.kind == "tool_result" and not is_nil(fragment("?->>'call_id'", r.data)),
        group_by: [r.session_id, fragment("?->>'call_id'", r.data)],
        select: %{
          session_id: r.session_id,
          call_id: fragment("?->>'call_id'", r.data),
          command: max(fragment("?->>'command'", r.data))
        }
      )

    from(d in Event,
      left_join: r in subquery(commands),
      on: r.session_id == d.session_id and r.call_id == fragment("?->>'call_id'", d.data),
      where: d.kind == "tool_decision",
      group_by: [d.agent, selected_as(:tool), selected_as(:command_prefix)],
      select: %{
        agent: d.agent,
        tool: selected_as(fragment("?->>'tool'", d.data), :tool),
        command:
          selected_as(fragment("coalesce(?->>'command', ?)", d.data, r.command), :command_prefix),
        by_user:
          selected_as(
            filter(
              count(d.id),
              fragment("?->>'decided_by' = 'user' AND ?->>'decision' = 'accept'", d.data, d.data)
            ),
            :by_user
          ),
        rejected: filter(count(d.id), fragment("?->>'decision' = 'reject'", d.data)),
        automatic: filter(count(d.id), fragment("?->>'decided_by' = 'config'", d.data))
      },
      order_by: [desc: selected_as(:by_user), desc: count(d.id)]
    )
    |> scope(filters)
    |> Repo.all()
  end

  @doc "Distinct team names, from events and metric points."
  def teams do
    events =
      from(e in Event,
        where: not is_nil(team_sql(e.attributes)),
        distinct: true,
        select: %{v: team_sql(e.attributes)}
      )

    points =
      from(p in MetricPoint,
        where: not is_nil(team_sql(p.attributes)),
        distinct: true,
        select: %{v: team_sql(p.attributes)}
      )

    from(s in subquery(union(events, ^points)), distinct: true, select: s.v, order_by: s.v)
    |> Repo.all()
  end

  @doc "Distinct agents that sent data."
  def agents do
    from(e in Event,
      where: not is_nil(e.agent),
      distinct: true,
      select: e.agent,
      order_by: e.agent
    )
    |> Repo.all()
  end

  @doc "The time of the oldest event, or nil when there is no data."
  def first_time, do: Repo.one(from e in Event, where: not is_nil(e.kind), select: min(e.time))

  def timezone, do: Application.get_env(:geared, :timezone, "Etc/UTC")

  defp requests(filters), do: from(e in Event, where: e.kind == "request") |> scope(filters)

  defp scope(query, filters) do
    query
    |> where([r], r.time >= ^filters.since and r.time < ^filters.until)
    |> then(fn q ->
      if filters[:team], do: where(q, [r], team_sql(r.attributes) == ^filters.team), else: q
    end)
    |> then(fn q -> if filters[:agent], do: where(q, [r], r.agent == ^filters.agent), else: q end)
  end

  defp sessions(filters) do
    events =
      from(e in Event,
        where: not is_nil(e.kind) and not is_nil(e.session_id),
        select: %{id: e.session_id}
      )
      |> scope(filters)

    points =
      from(p in MetricPoint,
        where: not is_nil(p.measure) and not is_nil(p.session_id),
        select: %{id: p.session_id}
      )
      |> scope(filters)

    from(s in subquery(union(events, ^points)), select: count(s.id, :distinct)) |> Repo.one()
  end

  defp tokens(filters) do
    requests(filters)
    |> select([e], %{
      "input_tokens" => sum(fragment("(?->>'input_tokens')::bigint", e.data)),
      "output_tokens" => sum(fragment("(?->>'output_tokens')::bigint", e.data)),
      "cache_read_tokens" => sum(fragment("(?->>'cache_read_tokens')::bigint", e.data)),
      "cache_creation_tokens" => sum(fragment("(?->>'cache_creation_tokens')::bigint", e.data))
    })
    |> Repo.one()
    |> Map.new(fn {k, v} -> {k, to_number(v)} end)
  end

  defp models(filters) do
    from(e in requests(filters),
      group_by: [selected_as(:model), e.agent],
      select: %{
        model: selected_as(fragment("?->>'model'", e.data), :model),
        agent: e.agent,
        tokens: sum(tokens_sql(e.data)),
        cost: sum(cost_sql(e.data))
      },
      order_by: [desc_nulls_last: sum(cost_sql(e.data)), desc: sum(tokens_sql(e.data))]
    )
    |> Repo.all()
    |> Enum.map(&%{&1 | tokens: to_number(&1.tokens)})
  end

  defp cost_by_team(requests) do
    from(e in requests,
      group_by: selected_as(:team),
      select: {selected_as(team_sql(e.attributes), :team), sum(cost_sql(e.data))},
      order_by: [desc_nulls_last: sum(cost_sql(e.data))]
    )
    |> Repo.all()
  end

  defp measures(filters) do
    from(p in MetricPoint,
      where: not is_nil(p.measure) and p.temporality == @delta,
      group_by: p.measure,
      select: {p.measure, sum(p.value)}
    )
    |> scope(filters)
    |> Repo.all()
    |> Map.new()
  end

  defp count_kind(filters, kind) do
    from(e in Event, where: e.kind == ^kind, select: count(e.id)) |> scope(filters) |> Repo.one()
  end

  defp tool_results(filters) do
    from(e in Event,
      where: e.kind == "tool_result",
      group_by: selected_as(:tool),
      select: %{
        tool: selected_as(fragment("?->>'tool'", e.data), :tool),
        calls: count(e.id),
        failures:
          selected_as(
            filter(count(e.id), fragment("(?->>'success')::boolean = false", e.data)),
            :failures
          )
      },
      order_by: [desc: selected_as(:failures), desc: count(e.id)]
    )
    |> scope(filters)
    |> Repo.all()
  end

  defp top_sessions(filters) do
    from(e in requests(filters),
      where: not is_nil(e.session_id),
      group_by: e.session_id,
      select: %{
        session_id: e.session_id,
        agent: max(e.agent),
        project: max(fragment("?->>'project'", e.attributes)),
        cost: sum(cost_sql(e.data)),
        requests: count(e.id)
      },
      order_by: [desc_nulls_last: sum(cost_sql(e.data))],
      limit: 10
    )
    |> Repo.all()
  end

  defp recent_sessions(filters) do
    sessions =
      from(e in Event,
        where: not is_nil(e.kind) and not is_nil(e.session_id),
        group_by: e.session_id,
        select: %{
          session_id: e.session_id,
          agent: max(e.agent),
          team: max(team_sql(e.attributes)),
          started: min(e.time),
          last_seen: max(e.time),
          cost: filter(sum(cost_sql(e.data)), e.kind == "request"),
          tokens: filter(sum(tokens_sql(e.data)), e.kind == "request")
        },
        order_by: [desc: max(e.time)],
        limit: 20
      )
      |> scope(filters)
      |> Repo.all()

    ids = Enum.map(sessions, & &1.session_id)

    measures =
      from(p in MetricPoint,
        where: p.session_id in ^ids and not is_nil(p.measure) and p.temporality == @delta,
        group_by: [p.session_id, p.measure],
        select: {p.session_id, p.measure, sum(p.value)}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), fn {_, m, v} -> {m, v} end)
      |> Map.new(fn {id, pairs} -> {id, Map.new(pairs)} end)

    Enum.map(sessions, fn s ->
      Map.merge(%{s | tokens: to_number(s.tokens)}, %{
        measures: Map.get(measures, s.session_id, %{})
      })
    end)
  end

  # Postgres makes the bucket list in the configured time zone, so Geared
  # needs no time zone database.
  defp buckets(%{since: since, until: until}, bucket) do
    Repo.query!(
      "SELECT generate_series(date_trunc($1, $2::timestamptz AT TIME ZONE $4), date_trunc($1, $3::timestamptz AT TIME ZONE $4), ('1 ' || $1)::interval)",
      [bucket, since, until, timezone()]
    ).rows
    |> Enum.map(&hd/1)
  end

  defp to_number(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_number(nil), do: 0
  defp to_number(n), do: n
end
