defmodule Geared.Analytics do
  @moduledoc """
  Reads activity for the pages. This module has the dashboard aggregates.
  `Geared.Analytics.Sessions` has the session timeline and
  `Geared.Analytics.Permissions` has the permission report and
  `Geared.Analytics.Outcomes` has the pull request outcomes.
  `Geared.Analytics.Query` has the shared SQL and the rules for summing.

  Filters: `since` and `until` (DateTime), `teams` (`:all` or a list) and
  `agent` and `person` (nil for all). See `Geared.Analytics.Query.scope/2`.
  """

  import Ecto.Query
  import Geared.Analytics.Query

  alias Geared.Analytics.{
    Attention,
    Context,
    CostFlow,
    Delivery,
    Mcp,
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
  The priced coverage of the spend of the filters:

  - `sessions`: the main sessions with an event in the window, and
    `session_share`, the share of them with a cost at any time (nil without
    sessions). Cursor sends no tokens and no cost without OpenTelemetry, so
    its sessions lower this share and not the share of the tokens.
  - `unpriced`: for each agent, the main sessions of the window that have
    no cost at any time, the most first.
  - `tokens` of all model requests, `priced_tokens` of the requests with a
    cost, and their `share` (nil without tokens). A row of a session hour
    adds its tokens in the share of its priced requests.
  - `cost` and `estimated`: the spend, and the part of it that Geared
    estimated from tokens and list prices (`Geared.Activity.Prices`).
  - `at_least?`: some tokens have no price, so the spend is a lower
    bound. A session that sends no tokens and no cost (Cursor without
    OpenTelemetry) does not count: nothing says what it missed.
  """
  def priced(filters) do
    [t] =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT coalesce(sum(t), 0) AS tokens,
          coalesce(sum(t * priced::float8 / requests) FILTER (WHERE requests > 0), 0) AS priced_tokens,
          coalesce(sum(cost), 0) AS cost, coalesce(sum(estimated_cost), 0) AS estimated,
          count(DISTINCT root) FILTER (WHERE events > 0) AS sessions
        FROM (SELECT input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens AS t,
          priced, requests, cost, estimated_cost, root, events FROM rows) r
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

    without = Enum.sum_by(unpriced, & &1.sessions)

    share = if(t.tokens > 0, do: t.priced_tokens / t.tokens)

    Map.merge(t, %{
      share: share,
      at_least?: share != nil and share < 1,
      session_share: if(t.sessions > 0, do: (t.sessions - without) / t.sessions),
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

  # The agent pull requests of the window, by the rule of the delivery page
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

  defdelegate session(session_id, filters, limit \\ 500, offset \\ 0, only \\ nil), to: Sessions
  defdelegate permissions(filters), to: Permissions
  defdelegate outcomes(filters, urls \\ nil), to: Outcomes
  defdelegate baseline(filters), to: Outcomes
  defdelegate delivery(filters), to: Delivery
  defdelegate overview(filters, human \\ nil), to: Overview
  defdelegate people(filters), to: People
  defdelegate adoption(filters, extra \\ []), to: People
  defdelegate supervision(filters, human \\ nil), to: Supervision, as: :load
  defdelegate supervision_teams(rows), to: Supervision, as: :teams
  defdelegate total_spend(filters), to: Overview
  defdelegate delivered_urls(filters, which), to: Overview

  @doc """
  The spend that never reached main of the window
  (`Geared.Analytics.CostFlow.summary/1`): `%{waste, total, share}`. The
  spend, context and delivery pages and the findings read this amount and
  share here, so they show the same numbers.
  """
  def waste(filters), do: filters |> CostFlow.rows() |> CostFlow.summary()

  defdelegate findings(filters, overview \\ nil, who \\ "people", tool_results \\ nil),
    to: Trim

  defdelegate attention(filters), to: Attention
  defdelegate cost_by_type(filters), to: Context
  defdelegate context_by_tool(filters), to: Context
  defdelegate skills(filters), to: Context

  @doc """
  The overview of a window, with what `GearedWeb.Answers.answers/3` needs:
  the total of the previous window of the same length, and the context.
  The previous total is nil when the data does not cover the whole previous
  window, so a change is never computed from part of a window.

  `human` has the human seconds of the window and of the previous window,
  from one query
  (`Geared.Analytics.Timing.human_seconds_windows/2`), so the cards of the
  home page do not read the spans again. The same query reads the human
  seconds of each UTC day of both windows, for the interval of a change
  (`intervals/2`) and the week by week chart of the home page.

  `previous_days` has the days of the previous window for that chart. A
  view that stopped (`view_stopped?/1`) has no change, so `previous` is
  nil, but the data covers the window before it, so the days stay.
  """
  def period(filters) do
    window = prior_window(filters)
    windows = [filters | if(window, do: [window], else: [])]
    days = Map.new(windows, &{&1, day_windows(&1)})

    %{human: human, baseline: baseline} =
      concurrently(%{
        human: fn ->
          Geared.Analytics.Timing.human_seconds_windows(
            filters,
            Enum.map(windows, &{&1.since, &1.until}) ++
              Enum.flat_map(Map.values(days), &Map.values/1)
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

    %{overview: overview, before: before} =
      concurrently(%{
        overview: fn -> overview(filters, with_days.(filters)) end,
        before: fn -> if window, do: overview(window, with_days.(window)).total end
      })

    previous = if view_stopped?(filters), do: nil, else: before

    %{
      overview: overview,
      previous: previous,
      previous_days: before && before.days,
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
  Outside a transaction, runs the functions of `funs` concurrently. Inside
  a transaction, runs them on the same connection. Returns a map
  from each key to the result of its function. Each concurrent task runs with the caller chain, so it uses the
  Ecto sandbox of a test. An exception in a function raises again in the
  caller, so a page shows the error page of that exception, such as the
  busy page for a database error.
  """
  def concurrently(funs) when is_map(funs) do
    # A transaction owns one connection and its snapshot.
    if Repo.in_transaction?() do
      Map.new(funs, fn {key, fun} -> {key, fun.()} end)
    else
      run_tasks(funs)
    end
  end

  defp run_tasks(funs) do
    funs
    |> Task.async_stream(
      fn {key, fun} ->
        try do
          {:ok, {key, fun.()}}
        rescue
          e -> {:raise, e, __STACKTRACE__}
        end
      end,
      timeout: :infinity,
      ordered: false,
      max_concurrency: max(map_size(funs), 1)
    )
    |> Map.new(fn
      {:ok, {:ok, pair}} -> pair
      {:ok, {:raise, e, stacktrace}} -> reraise e, stacktrace
    end)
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
  Leverage and Cost per change (`GearedWeb.Metrics`), as a
  map from the metric to `{low, high}`, or nil without a previous period.
  Each sample draws the days of each period again with replacement, and a
  day keeps its deliveries, hours and spend together.
  """
  def intervals(_now, nil), do: %{}

  def intervals(now, previous) do
    stats = [
      leverage: fn days -> ratio(days, :interactive, :hours) end,
      cost_per_change: fn days -> ratio(days, :spend, :deliveries) end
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

  With a `step` of a month preset (`GearedWeb.DateRange.filters/3`), the
  previous window is the same window one calendar month earlier, in the
  dashboard time zone: the whole month before for `:month`, the same days
  of the month before for `:month_to_date`. A day that the month before
  does not have, such as Mar 31, becomes its last day.

  A view that stopped (`view_stopped?/1`) has no whole window, so it has no
  previous window either. `prior_window/1` gives the window without this
  rule.
  """
  def previous_window(filters) do
    if not view_stopped?(filters), do: prior_window(filters)
  end

  @doc """
  The window before the window of `filters`, as `previous_window/1`, when
  the data covers it, also for a view that stopped: for the weeks of a
  chart and for the stage that a person left.
  """
  def prior_window(filters) do
    first = first_time()
    {since, until} = previous_bounds(filters)

    if first && DateTime.compare(first, since) != :gt,
      do: %{filters | since: since, until: until}
  end

  @doc """
  True when the data of the view stops before the end of the window of
  `filters`: its newest event (`view_until`, from
  `GearedWeb.DateRange.filters/3`) is older than the end (`stopped?/2`).
  Then the view has no whole window, so no change shows. The end of the
  window is the data end of the org, not now: when the whole org stopped,
  both windows are still whole. "No data since"
  (`GearedWeb.Freshness.stopped/2`) compares with now, so it shows
  whenever this rule is true (see `GearedWeb.DateRange`).
  """
  def view_stopped?(%{view_until: at, until: until}), do: stopped?(at, until)
  def view_stopped?(_filters), do: false

  @doc """
  True when the data stops before `until`: more than 48 hours of Monday to
  Friday pass from `at` to `until`, with the days of the dashboard time
  zone (`timezone/0`). A weekend without work is not a stop, so a person
  whose last event was on Friday evening has not stopped on Monday
  morning. A gap of 48 hours or less is never a stop, so it needs no
  query.
  """
  def stopped?(at, until) do
    DateTime.diff(until, at) > 48 * 3600 and weekday_seconds(at, until) > 48 * 3600
  end

  # Each local day from `from` to `to` is a row. A local day starts and
  # ends at local midnight, so a day with a change of clock has 23 or 25
  # hours.
  defp weekday_seconds(from, to) do
    %{rows: [[seconds]]} =
      Repo.query!(
        """
        SELECT coalesce(sum(extract(epoch FROM
          least((d + interval '1 day') AT TIME ZONE $3, $2) - greatest(d AT TIME ZONE $3, $1))), 0)::float
        FROM generate_series(date_trunc('day', $1 AT TIME ZONE $3), $2 AT TIME ZONE $3, interval '1 day') AS d
        WHERE extract(isodow FROM d) < 6
        """,
        [from, to, timezone()]
      )

    seconds
  end

  defp previous_bounds(%{step: step} = filters) when step in [:month, :month_to_date] do
    %{rows: [[since, until]]} =
      Repo.query!(
        "SELECT (($1::timestamptz AT TIME ZONE $3) - interval '1 month') AT TIME ZONE $3, (($2::timestamptz AT TIME ZONE $3) - interval '1 month') AT TIME ZONE $3",
        [filters.since, filters.until, timezone()]
      )

    {since, until}
  end

  defp previous_bounds(filters),
    do: {DateTime.add(filters.since, -DateTime.diff(filters.until, filters.since)), filters.since}

  @doc """
  The team names of the sessions, from events and metric points. Names that
  differ only in case are one team, with its display name
  (`Geared.Analytics.Query.team_names_sql/0`).
  """
  def teams(filters \\ %{}) do
    filters |> team_names() |> Enum.sort() |> Enum.map(&elem(&1, 1))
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

  @doc """
  The UTC times `times` as naive times in the dashboard time zone, in the
  same order. Postgres converts them, because Elixir has no time zone
  database here.
  """
  def local_times(times) do
    Repo.query!(
      "SELECT (t AT TIME ZONE $2)::timestamp FROM unnest($1::timestamptz[]) WITH ORDINALITY AS u(t, i) ORDER BY i",
      [times, timezone()]
    ).rows
    |> Enum.map(fn [t] -> t end)
  end

  @doc "The API errors that the agents reported in the filters."
  def api_errors(filters) do
    [%{value: value}] =
      Rollups.all(
        "session_hours",
        filters,
        "SELECT coalesce(sum(api_errors), 0) AS value FROM rows"
      )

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

  @doc """
  The tokens and the cost of each model and agent in the filters, the
  highest cost first. A model without a list price has the cost nil.
  `estimated` is the part of the cost that is an estimate from tokens and
  list prices, nil without one.
  """
  def models(filters) do
    Rollups.all(
      "session_hour_models",
      filters,
      """
      SELECT model, agent,
        coalesce(sum(input_tokens + output_tokens + cache_read_tokens + cache_creation_tokens), 0) AS tokens,
        sum(cost) AS cost, sum(estimated_cost) AS estimated
      FROM rows GROUP BY model, agent
      ORDER BY sum(cost) DESC NULLS LAST, 3 DESC
      """
    )
  end

  @doc """
  The main sessions with requests of `model`, as in the rows of `models/1`,
  as a map of each session to the cost of its requests of `model` (nil
  without a priced request). The costs add up to the cost of the rows of
  the model.
  """
  def model_session_costs(filters, model) do
    Rollups.all(
      "session_hour_models",
      filters,
      "SELECT root AS id, sum(cost) AS cost FROM rows WHERE model = $9 GROUP BY root",
      [model]
    )
    |> Map.new(&{&1.id, &1.cost})
  end

  @doc """
  The main sessions that used `tool`: a call or a hook call, as the
  sessions of a tool row of `Geared.Analytics.Mcp.page/1`. The rows match
  by `Geared.Analytics.Mcp.same_tool_sql/3`, so a link with either
  spelling of an MCP server finds the tool.
  """
  def tool_sessions(filters, tool), do: tool_root_ids(filters, tool, "#{Mcp.calls_sql()} > 0")

  @doc "The main sessions with a failed call of `tool`, as in `tool_results/1`."
  def tool_error_sessions(filters, tool), do: tool_root_ids(filters, tool, "failures > 0")

  defp tool_root_ids(filters, tool, condition) do
    Rollups.all(
      "session_hour_tools",
      filters,
      "SELECT DISTINCT root AS id FROM rows WHERE #{condition} AND #{Mcp.same_tool_sql("tool", 9, 10)}",
      [tool, Mcp.names(filters)]
    )
    |> Enum.map(& &1.id)
  end

  @doc "The spend of each team in the filters as `{team, cost}`, the highest first."
  def cost_by_team(filters) do
    Rollups.all(
      "session_hours",
      filters,
      "SELECT team, sum(cost) AS cost FROM rows WHERE requests > 0 GROUP BY team ORDER BY 2 DESC NULLS LAST"
    )
    |> Enum.map(&{&1.team, &1.cost})
  end

  @doc """
  The spend of each subscription plan in the filters, as `{plan, cost,
  estimated}`, the highest cost first. The plan of a session comes from
  `Geared.Activity.SessionFacts`. The spend of the sessions without a plan
  has the plan nil. The rows add up to the spend of `headline/1`.
  """
  def cost_by_plan(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT f.plan, sum(r.cost) AS cost, sum(r.estimated_cost) AS estimated
      FROM rows r
      LEFT JOIN (
        SELECT session_id, max(plan) AS plan FROM session_facts
        WHERE session_id IN (SELECT session_id FROM rows) GROUP BY session_id
      ) f ON f.session_id = r.session_id
      WHERE r.requests > 0
      GROUP BY 1 ORDER BY 2 DESC NULLS LAST
      """
    )
    |> Enum.map(&{&1.plan, &1.cost, &1.estimated})
  end

  @doc """
  The part of the spend of each `person` or `team` in the filters that is
  an estimate from tokens and list prices (`Geared.Activity.Prices`), as a
  map. A key without an estimate is not in the map.
  """
  def estimated_by(filters, group) when group in ~w(person team) do
    Rollups.all(
      "session_hours",
      filters,
      "SELECT #{group} AS key, sum(estimated_cost) AS estimated FROM rows WHERE estimated_cost > 0 GROUP BY 1"
    )
    |> Map.new(&{&1.key, &1.estimated})
  end

  @doc """
  The sums of the measures of the metric points in the filters, by name,
  such as `edits_accepted` and `human_seconds`. Metric points are few, and
  some have no session (Codex), so the measures come from the raw points.
  """
  def measures(filters) do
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

  @doc """
  The buckets of the window of `filters`, as naive times in the dashboard
  time zone. Postgres makes the list, so Geared needs no time zone
  database.
  """
  def buckets(%{since: since, until: until}, bucket) do
    # The window ends before `until`, so a window that ends at a local
    # midnight has no empty bucket for the next day.
    Repo.query!(
      "SELECT generate_series(date_trunc($1, $2::timestamptz AT TIME ZONE $4), date_trunc($1, ($3::timestamptz - interval '1 microsecond') AT TIME ZONE $4), ('1 ' || $1)::interval)",
      [bucket, since, until, timezone()]
    ).rows
    |> Enum.map(&hd/1)
  end
end
