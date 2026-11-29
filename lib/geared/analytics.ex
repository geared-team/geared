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

  alias Geared.{Repo, Rollups}
  alias Geared.Activity.{Event, MetricPoint, SessionFacts}
  alias Geared.Outcomes.PullRequest

  @doc """
  Filters: `since` and `until` (DateTime), `teams` (`:all` or a list) and
  `agent` and `person` (nil for all). See `Geared.Analytics.Query.scope/2`.
  """
  def summary(filters) do
    %{
      headline: headline(filters),
      cost_by_team: cost_by_team(filters),
      models: models(filters),
      tokens: tokens(filters),
      measures: measures(filters),
      tool_results: tool_results(filters),
      api_errors: hours(filters, "coalesce(sum(api_errors), 0)"),
      top_sessions: top_sessions(filters),
      recent_sessions: recent_sessions(filters)
    }
  end

  @doc """
  The priced coverage of the spend of the filters: the `tokens` of all
  model requests, the `priced_tokens` of the requests with a cost
  (reported, or estimated from list prices), their `share` (nil without
  tokens), and for each agent the main sessions of the window that have no
  cost at any time (`unpriced`, the most first). Cursor sends no tokens and
  no cost, so its sessions show only in `unpriced`. A row of a session
  hour adds its tokens in the share of its priced requests.
  """
  def priced(filters) do
    [t] =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT coalesce(sum(t), 0) AS tokens,
          coalesce(sum(t * priced::float8 / requests) FILTER (WHERE requests > 0), 0) AS priced_tokens
        FROM (SELECT input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens AS t,
          priced, requests FROM rows) r
        """
      )

    # A session without a priced request in the window can have one
    # outside it, so the candidates go through the cost of all time.
    candidates =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT root, max(agent) AS agent FROM rows WHERE events > 0
        GROUP BY root HAVING sum(priced) = 0
        """
      )

    costs = session_costs(Enum.map(candidates, & &1.root))

    unpriced =
      candidates
      |> Enum.reject(&Map.has_key?(costs, &1.root))
      |> Enum.frequencies_by(& &1.agent)
      |> Enum.map(fn {agent, n} -> %{agent: agent, sessions: n} end)
      |> Enum.sort_by(&{-&1.sessions, &1.agent})

    Map.merge(t, %{
      share: if(t.tokens > 0, do: t.priced_tokens / t.tokens),
      unpriced: unpriced
    })
  end

  @doc "Headline numbers for one window. The dashboard compares two windows."
  def headline(filters) do
    [h] =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT count(DISTINCT root) AS sessions, coalesce(sum(cost), 0) AS cost,
          coalesce(sum(estimated_cost), 0) AS estimated_cost,
          coalesce(sum(input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens), 0) AS tokens,
          coalesce(sum(commits), 0) AS commits
        FROM rows
        """
      )

    measures = measures(filters)

    h
    |> Map.merge(pull_request_output(filters))
    |> Map.merge(%{
      agent_seconds: measures["agent_seconds"] || 0.0,
      human_seconds: measures["human_seconds"] || 0.0
    })
  end

  # The agent pull requests of the window, by the rule of the outcomes page
  # (`Geared.Analytics.Outcomes`): a link in the window. The lines are the
  # additions and deletions that the GitHub sync read, nil before a sync.
  # The commits come from the commit events, as on the delivery page.
  defp pull_request_output(filters) do
    urls =
      from(e in Event,
        where: e.kind == "pull_request",
        distinct: true,
        select: %{url: fragment("?->>'url'", e.data)}
      )
      |> scope(Map.delete(filters, :person))
      |> person_sessions(filters)

    from(u in subquery(urls),
      left_join: p in PullRequest,
      on: p.url == u.url,
      select: %{
        pull_requests: count(u.url),
        lines_added: sum(p.additions),
        lines_removed: sum(p.deletions)
      }
    )
    |> Repo.one()
  end

  @doc """
  Sessions, tokens and cost for each time bucket and agent, in the
  dashboard time zone. Buckets with no data are included, so every series
  has the same length.
  """
  def series(filters, bucket) when bucket in ["hour", "day", "week"] do
    rows =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT date_trunc($9, (hour AT TIME ZONE 'UTC') AT TIME ZONE $10) AS bucket, agent,
          count(DISTINCT root) AS sessions,
          coalesce(sum(input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens), 0) AS tokens,
          sum(cost) AS cost
        FROM rows WHERE events > 0 GROUP BY 1, 2
        """,
        [bucket, timezone()],
        hours: true
      )

    %{buckets: buckets(filters, bucket), rows: rows}
  end

  defdelegate session(session_id, filters, limit \\ 500, offset \\ 0), to: Sessions
  defdelegate session_cost_before(session_id, offset), to: Sessions
  defdelegate permissions(filters), to: Permissions
  defdelegate outcomes(filters), to: Outcomes
  defdelegate survival_curve(filters), to: Outcomes
  defdelegate baseline(filters), to: Outcomes
  defdelegate delivery(filters), to: Delivery
  defdelegate overview(filters, human \\ nil), to: Overview
  defdelegate people(filters), to: People
  defdelegate loom(filters), to: People
  defdelegate seats(filters, seats, now), to: People
  defdelegate adoption(filters, extra \\ []), to: People
  defdelegate turn_mix(filters), to: Geared.Analytics.TurnClasses, as: :mix
  defdelegate supervision(filters, human \\ nil), to: Supervision, as: :load
  defdelegate supervision_teams(rows), to: Supervision, as: :teams
  defdelegate supervision_trend(filters), to: Supervision, as: :trend
  defdelegate person_pull_requests(filters), to: People, as: :pull_requests
  defdelegate person_numbers(filters), to: People, as: :numbers
  defdelegate leverage_trail(filters, human \\ %{}), to: Overview
  defdelegate total_spend(filters), to: Overview
  defdelegate findings(filters, overview \\ nil, who \\ "people"), to: Trim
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

  `human` has the human seconds of the window, of the previous window and
  of the weeks of the leverage map, from one query
  (`Geared.Analytics.Timing.human_seconds_windows/2`), so the cards of the
  home page do not read the spans again. The same query reads the human
  seconds of each UTC day of both windows, for the interval of a change
  (`intervals/2`). Without a previous window there is no change, so it
  reads no days.
  """
  def period(filters) do
    window = previous_window(filters)
    windows = [filters | if(window, do: [window], else: [])]
    days = if window, do: Map.new(windows, &{&1, day_windows(&1)}), else: %{}

    %{human: human, baseline: baseline} =
      concurrently(%{
        human: fn ->
          Geared.Analytics.Timing.human_seconds_windows(
            filters,
            Enum.map(windows, &{&1.since, &1.until}) ++
              Overview.trail_windows(filters) ++ Enum.flat_map(Map.values(days), &Map.values/1)
          )
        end,
        baseline: fn -> baseline(filters) end
      })

    with_days = fn w ->
      case days[w] do
        nil ->
          human[{w.since, w.until}]

        keys ->
          day_seconds = Map.new(keys, fn {day, key} -> {day, human[key].total} end)
          Map.put(human[{w.since, w.until}], :days, day_seconds)
      end
    end

    %{overview: overview, previous: previous} =
      concurrently(%{
        overview: fn -> overview(filters, with_days.(filters)) end,
        previous: fn -> if window, do: overview(window, with_days.(window)).total end
      })

    %{
      overview: overview,
      previous: previous,
      human: human,
      context: %{
        github: Geared.Outcomes.status(),
        coverage: overview.coverage,
        baseline: baseline,
        intervals: intervals(overview.total, previous)
      }
    }
  end

  @doc """
  Runs the functions of the map `funs` at the same time and returns a map
  from each key to the result of its function. Each function runs in a
  task, so it keeps the store and the organization of the caller
  (`Geared.ClickHouse`) and the Ecto sandbox of a test.
  """
  def concurrently(funs) when is_map(funs) do
    funs
    |> Task.async_stream(fn {key, fun} -> {key, fun.()} end,
      timeout: :infinity,
      ordered: false,
      max_concurrency: max(map_size(funs), 1)
    )
    |> Map.new(fn {:ok, pair} -> pair end)
  end

  # The UTC days of the window, cut at its ends, as a map from the day to
  # its window `{since, until}`.
  defp day_windows(%{since: since, until: until}) do
    midnights =
      Stream.iterate(Date.add(DateTime.to_date(since), 1), &Date.add(&1, 1))
      |> Stream.map(&DateTime.new!(&1, ~T[00:00:00], "Etc/UTC"))
      |> Enum.take_while(&(DateTime.compare(&1, until) == :lt))

    bounds = [since | midnights] ++ [until]

    bounds
    |> Enum.zip(tl(bounds))
    |> Map.new(fn {s, _u} = key -> {DateTime.to_date(s), key} end)
  end

  @doc """
  The 95% bootstrap interval of the change from the previous period of
  Leverage, Cost per change and Escape rate (`GearedWeb.Metrics`), as a
  map from the metric to `{low, high}`, or nil without a previous period.
  Each sample draws the days of each period again with replacement, and a
  day keeps its deliveries, hours and spend together.
  """
  def intervals(_now, nil), do: %{}

  def intervals(now, previous) do
    stats = [
      leverage: fn days -> ratio(days, :interactive, :hours) end,
      cost_per_change: fn days -> ratio(days, :spend, :deliveries) end,
      escape_rate: fn days -> ratio(days, :escaped, :deliveries) end
    ]

    groups = %{now: now.days, before: previous.days}

    Map.new(stats, fn {metric, stat} ->
      change = fn g ->
        with a when is_number(a) <- stat.(g.now),
             b when is_number(b) <- stat.(g.before),
             do: a - b
      end

      %{low: low, high: high} = Geared.Analytics.Stats.bootstrap(groups, change, 1000)
      {metric, low && {low, high}}
    end)
  end

  defp ratio(days, num, den) do
    d = Enum.sum_by(days, &Map.fetch!(&1, den))
    if d > 0, do: Enum.sum_by(days, &Map.fetch!(&1, num)) / d
  end

  @doc """
  The filters of the window of the same length before the window of
  `filters`, or nil when the data does not cover the whole previous window.
  A change from the previous period compares only whole windows.
  """
  def previous_window(filters) do
    first = first_time()
    since = DateTime.add(filters.since, -DateTime.diff(filters.until, filters.since))

    if first && DateTime.compare(first, since) != :gt,
      do: %{filters | since: since, until: filters.since}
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

  @doc """
  The teams of the sessions of `person`, at any time and for any viewer.
  A lead sees the rows of their own teams (`Geared.Analytics.Query`), so
  these teams decide which leads see the person.
  """
  def person_teams(person) do
    sessions = from(f in SessionFacts, where: f.person == ^person, select: f.session_id)

    from(f in SessionFacts,
      where: f.session_id in subquery(sessions) and not is_nil(f.team),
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

  # One sum over the hour rows in the filters.
  defp hours(filters, sql) do
    [%{value: value}] = Rollups.all("session_hours", filters, "SELECT #{sql} AS value FROM rows")
    value
  end

  @doc "Tokens of each type of the requests in the filters."
  def tokens(filters) do
    [t] =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT coalesce(sum(input_tokens), 0) AS input_tokens, coalesce(sum(output_tokens), 0) AS output_tokens,
          coalesce(sum(cache_read_tokens), 0) AS cache_read_tokens,
          coalesce(sum(cache_creation_tokens), 0) AS cache_creation_tokens
        FROM rows
        """
      )

    Map.new(t, fn {k, v} -> {Atom.to_string(k), v} end)
  end

  defp models(filters) do
    Rollups.all(
      "session_hour_models",
      filters,
      """
      SELECT model, agent,
        coalesce(sum(input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens), 0) AS tokens,
        sum(cost) AS cost
      FROM rows GROUP BY model, agent
      ORDER BY sum(cost) DESC NULLS LAST, 3 DESC
      """
    )
  end

  @doc "The main sessions with requests of `model`, as in the model rows of `summary/1`."
  def model_sessions(filters, model) do
    Rollups.all(
      "session_hour_models",
      filters,
      "SELECT DISTINCT root AS id FROM rows WHERE model = $9",
      [model]
    )
    |> Enum.map(& &1.id)
  end

  @doc "The main sessions with a call of `tool`, as in `tool_results/1`."
  def tool_sessions(filters, tool) do
    Rollups.all(
      "session_hour_tools",
      filters,
      "SELECT DISTINCT root AS id FROM rows WHERE tool = $9 AND calls > 0",
      [tool]
    )
    |> Enum.map(& &1.id)
  end

  @doc "The main sessions with a failed call of `tool`, as in `tool_results/1`."
  def tool_error_sessions(filters, tool) do
    Rollups.all(
      "session_hour_tools",
      filters,
      "SELECT DISTINCT root AS id FROM rows WHERE tool = $9 AND failures > 0",
      [tool]
    )
    |> Enum.map(& &1.id)
  end

  defp cost_by_team(filters) do
    Rollups.all(
      "session_hours",
      filters,
      "SELECT team, sum(cost) AS cost FROM rows WHERE requests > 0 GROUP BY team ORDER BY 2 DESC NULLS LAST"
    )
    |> Enum.map(&{&1.team, &1.cost})
  end

  # Metric points are few, and some have no session (Codex), so the
  # measures come from the raw points.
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

  @doc """
  Calls and failures of each tool in the filters, and `failed_sessions`,
  the main sessions with a failed call of the tool
  (`tool_error_sessions/2`).
  """
  def tool_results(filters) do
    Rollups.all(
      "session_hour_tools",
      filters,
      """
      SELECT tool, sum(calls) AS calls, sum(failures) AS failures,
        count(DISTINCT root) FILTER (WHERE failures > 0) AS failed_sessions
      FROM rows
      GROUP BY tool HAVING sum(calls) > 0
      ORDER BY 3 DESC, 2 DESC
      """
    )
  end

  defp top_sessions(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT session_id, max(agent) AS agent, max(project) AS project, sum(cost) AS cost,
        sum(requests) AS requests
      FROM rows WHERE requests > 0 GROUP BY session_id
      ORDER BY sum(cost) DESC NULLS LAST LIMIT 10
      """
    )
  end

  defp recent_sessions(filters) do
    sessions =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT session_id, max(agent) AS agent, max(team) AS team, min(first) AS started,
          max(last) AS last_seen, sum(cost) AS cost,
          coalesce(sum(input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens), 0) AS tokens,
          coalesce(sum(commits), 0) AS commits
        FROM rows WHERE events > 0 GROUP BY session_id
        ORDER BY max(last) DESC LIMIT 20
        """
      )
      |> Enum.map(&%{&1 | started: utc(&1.started), last_seen: utc(&1.last_seen)})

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

    Enum.map(sessions, &Map.put(&1, :measures, Map.get(measures, &1.session_id, %{})))
  end

  defp utc(%NaiveDateTime{} = t), do: DateTime.from_naive!(t, "Etc/UTC")
  defp utc(t), do: t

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
