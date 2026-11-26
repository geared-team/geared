defmodule Geared.Analytics do
  @moduledoc """
  Reads activity for the pages. This module has the dashboard aggregates.
  `Geared.Analytics.Sessions` has the session timeline and
  `Geared.Analytics.Permissions` has the permission report and
  `Geared.Analytics.Outcomes` has the pull request outcomes.
  `Geared.Analytics.Query` has the shared SQL and the rules for summing.
  """

  import Ecto.Query
  import Geared.Analytics.Query

  alias Geared.Analytics.{
    Attention,
    Configs,
    Context,
    Delivery,
    Modes,
    Outcomes,
    Overview,
    People,
    Permissions,
    Sessions,
    Supervision,
    Trim
  }

  alias Geared.Repo
  alias Geared.Activity.{Event, MetricPoint, SessionFacts}

  @doc """
  Filters: `since` and `until` (DateTime), `teams` (`:all` or a list) and
  `agent` and `person` (nil for all). See `Geared.Analytics.Query.scope/2`.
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
        left_join: t in subquery(threads(filters)),
        on: t.thread == e.session_id,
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
          sessions: count(root_sql(e.session_id, t), :distinct),
          tokens: filter(sum(tokens_sql(e.data)), e.kind == "request"),
          cost: filter(sum(cost_sql(e.data)), e.kind == "request")
        }
      )
      |> scope(filters)
      |> Repo.all()
      |> Enum.map(&%{&1 | tokens: to_number(&1.tokens)})

    %{buckets: buckets(filters, bucket), rows: rows}
  end

  defdelegate session(session_id, filters, limit \\ 500, offset \\ 0), to: Sessions
  defdelegate session_cost_before(session_id, offset), to: Sessions
  defdelegate permissions(filters), to: Permissions
  defdelegate outcomes(filters), to: Outcomes
  defdelegate survival_curve(filters), to: Outcomes
  defdelegate baseline(filters), to: Outcomes
  defdelegate delivery(filters), to: Delivery
  defdelegate overview(filters), to: Overview
  defdelegate people(filters), to: People
  defdelegate loom(filters), to: People
  defdelegate seats(filters, seats, now), to: People
  defdelegate supervision(filters), to: Supervision, as: :load
  defdelegate supervision_teams(rows), to: Supervision, as: :teams
  defdelegate supervision_trend(filters), to: Supervision, as: :trend
  defdelegate person_pull_requests(filters), to: People, as: :pull_requests
  defdelegate leverage_trail(filters), to: Overview
  defdelegate spend_flow(filters), to: Overview
  defdelegate total_spend(filters), to: Overview
  defdelegate findings(filters, overview \\ nil), to: Trim
  defdelegate attention(filters), to: Attention
  defdelegate work_types(filters), to: Attention
  defdelegate mode_split(filters, total), to: Modes, as: :split
  defdelegate configs(filters), to: Configs
  defdelegate cost_by_type(filters), to: Context
  defdelegate cost_by_thread(filters), to: Context
  defdelegate cost_by_age(filters), to: Context
  defdelegate context_by_tool(filters), to: Context
  defdelegate skills(filters), to: Context

  @doc """
  The overview of a window, with what `GearedWeb.Answers.answers/3` needs:
  the total of the previous window of the same length, and the context.
  The previous total is nil when the data does not cover the whole previous
  window, so a change is never computed from part of a window.
  """
  def period(filters) do
    overview = overview(filters)
    first = first_time()
    previous_since = DateTime.add(filters.since, -DateTime.diff(filters.until, filters.since))

    previous =
      if first && DateTime.compare(first, previous_since) != :gt,
        do: overview(%{filters | since: previous_since, until: filters.since}).total

    %{
      overview: overview,
      previous: previous,
      context: %{
        github: Geared.Outcomes.status(),
        coverage: overview.coverage,
        baseline: baseline(filters)
      }
    }
  end

  @doc """
  The team names that a scope may choose from: all names in the data for
  `:all`, else the given names.
  """
  def teams(:all), do: teams()
  def teams(names) when is_list(names), do: Enum.sort(names)

  @doc "Distinct team names of the sessions, from events and metric points."
  def teams do
    from(f in SessionFacts,
      where: not is_nil(f.team),
      distinct: true,
      select: f.team,
      order_by: f.team
    )
    |> Repo.all()
  end

  @doc "Distinct agents of the sessions."
  def agents do
    from(f in SessionFacts,
      where: not is_nil(f.agent),
      distinct: true,
      select: f.agent,
      order_by: f.agent
    )
    |> Repo.all()
  end

  @doc """
  The time from which the raw rows are complete: the oldest event, or the
  retention limit when it is later, because retention keeps the pull
  request links older than the limit. Nil when there is no data.
  """
  def first_time do
    first = Repo.one(from e in Event, where: not is_nil(e.kind), select: min(e.time))

    case Geared.Retention.raw_days() do
      days when is_integer(days) and not is_nil(first) ->
        Enum.max([first, DateTime.add(DateTime.utc_now(), -days * 86_400)], DateTime)

      _ ->
        first
    end
  end

  def timezone, do: Application.get_env(:geared, :timezone, "Etc/UTC")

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

    from(s in subquery(union(events, ^points)),
      left_join: t in subquery(threads(filters)),
      on: t.thread == s.id,
      select: count(root_sql(s.id, t), :distinct)
    )
    |> Repo.one()
  end

  @doc "Tokens of each type of the requests in the filters."
  def tokens(filters) do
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
      where: not is_nil(p.measure) and p.temporality == delta(),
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

  @doc "Calls and failures of each tool in the filters."
  def tool_results(filters) do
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
        where: p.session_id in ^ids and not is_nil(p.measure) and p.temporality == delta(),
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
end
