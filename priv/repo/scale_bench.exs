# Times the data loading of each page and of the weekly digest, with the
# same Analytics calls as the `load` function of each LiveView, for windows
# of 7, 30, 90 and 180 days. Run it on the data of `scale_seeds.exs`:
#
#     GEARED_DEV_DB=geared_scale mix run --no-start priv/repo/scale_bench.exs
#
# GEARED_BENCH_DAYS sets the windows (default "7,30,90,180"),
# GEARED_BENCH_RUNS the runs for each cell (default 3, the table shows the
# median), GEARED_BENCH_WARMUP=0 skips the first run that warms the cache,
# and GEARED_BENCH_ONLY a comma-separated list of pages.
# GEARED_BENCH_QUERIES=1 prints the slowest queries of each cell.
# GEARED_BENCH_NO_TIMEOUT=1 removes the 15 s query timeout of the repo, to
# measure pages that fail in the app.

alias Geared.Analytics
alias GearedWeb.Leverage

Logger.configure(level: :warning)

if System.get_env("GEARED_BENCH_NO_TIMEOUT") do
  repo = Application.get_env(:geared, Geared.Repo)
  Application.put_env(:geared, Geared.Repo, Keyword.put(repo, :timeout, :infinity))
end

# For example GEARED_BENCH_PG="work_mem=64MB,jit=off", to try Postgres settings.
if (settings = System.get_env("GEARED_BENCH_PG")) not in [nil, ""] do
  parameters =
    for pair <- String.split(settings, ","),
        [k, v] = String.split(pair, "="),
        do: {String.to_atom(k), v}

  repo = Application.get_env(:geared, Geared.Repo)
  Application.put_env(:geared, Geared.Repo, Keyword.put(repo, :parameters, parameters))
end

# The schedulers would query the database during the measures.
Application.put_env(:geared, Geared.Notify.Scheduler, enabled: false)
Application.put_env(:geared, Geared.Retention, enabled: false)
Application.put_env(:geared, Geared.Rollups.Worker, enabled: false)
Application.put_env(:geared, Geared.Outcomes.Scheduler, enabled: false)
{:ok, _} = Application.ensure_all_started(:geared)

env = fn name, default -> System.get_env(name, default) end

windows =
  env.("GEARED_BENCH_DAYS", "7,30,90,180") |> String.split(",") |> Enum.map(&String.to_integer/1)

runs = env.("GEARED_BENCH_RUNS", "3") |> String.to_integer()
warmup? = env.("GEARED_BENCH_WARMUP", "1") != "0"
only = env.("GEARED_BENCH_ONLY", "") |> String.split(",", trim: true)

access = %{teams: :all, person: nil, agent: nil}

person =
  Geared.Repo.query!(
    "SELECT attributes->>'user.email' FROM events WHERE kind = 'request' AND attributes->>'user.email' IS NOT NULL LIMIT 1"
  ).rows
  |> List.first()
  |> List.first()

team = "platform"

roster =
  Geared.Repo.query!(
    "SELECT DISTINCT lower(coalesce(otel_person, person)) FROM session_facts WHERE coalesce(otel_person, person) IS NOT NULL"
  ).rows
  |> List.flatten()
  |> Kernel.++(for i <- 1..20, do: "nobody#{i}@example.com")

# The session with the most events in the last 7 days.
session_id =
  Geared.Repo.query!(
    "SELECT session_id FROM events WHERE kind = 'request' AND time > now() - interval '7 days' GROUP BY 1 ORDER BY count(*) DESC LIMIT 1"
  ).rows
  |> List.first()
  |> List.first()

pages = [
  {"/",
   fn f ->
     Analytics.first_time()
     period = Analytics.period(f)
     report = Leverage.report_data(f, period)
     Analytics.CostFlow.waterfall(report.cost.rows)
     Analytics.teams(:all)
   end},
  # The home page of a lead, who sees one team.
  {"/ (one team)",
   fn f ->
     f = %{f | teams: [team]}
     period = Analytics.period(f)
     Leverage.report_data(f, period)
   end},
  # The calls of the LiveView, in the same order and with the same tasks.
  {"/people",
   fn f ->
     human = Task.async(fn -> Geared.Analytics.People.human_seconds(f) end)
     p = Analytics.people(f)
     human = Task.await(human, :infinity)
     numbers = Task.async(fn -> Geared.Analytics.People.numbers(f, human) end)
     f |> Analytics.supervision(human[{f.since, f.until}]) |> Analytics.supervision_teams()
     Analytics.loom(%{f | since: DateTime.add(f.until, -7 * 86_400)})
     Analytics.seats(f, Geared.Seats.counts(), f.until)
     Analytics.adoption(f, for(r <- p.people, r.person, do: {r.person, r.team}))
     Analytics.turn_mix(f)
     Analytics.teams(:all)
     Task.await(numbers, :infinity)
   end},
  # The adoption stages without a roster, and with a roster of every
  # person of the data and 20 people without data, so the check of an
  # earlier active day reads the whole history.
  {"stages", fn f -> Geared.Analytics.Stages.people(f, %{}) end},
  {"stages (roster)", fn f -> Geared.Analytics.Stages.people(f, %{"platform" => roster}) end},
  {"/people?view=team",
   fn f ->
     bucket = if DateTime.diff(f.until, f.since) > 30 * 86_400, do: "week", else: "day"
     Geared.Analytics.Profile.fleet(f, bucket)
     Analytics.teams(:all)
   end},
  {"/people/:person",
   fn f ->
     f = %{f | person: person}

     extra =
       Task.async(fn ->
         Geared.Analytics.People.trend(f)
         Geared.Analytics.Profile.profile(f)
         Analytics.configs(f)
       end)

     period = Analytics.period(f)
     Geared.Analytics.SessionList.list(f, limit: 10)
     Analytics.loom(f)
     Leverage.report_data(f, period)
     Analytics.supervision_trend(f)
     Analytics.supervision(f)
     Analytics.person_pull_requests(f)
     Task.await(extra, :infinity)
   end},
  {"/delivery", fn f -> Analytics.delivery(f) end},
  {"/outcomes",
   fn f ->
     Analytics.survival_curve(f)
     rows = f |> Analytics.outcomes() |> Map.fetch!(:rows)
     Geared.Analytics.CostQuality.quadrant(rows, Geared.Analytics.SlipFlow.flows(rows), :agent)
     columns = GearedWeb.OutcomesLive.columns()
     table = GearedWeb.Table.params(%{}, columns, {"opened", "desc"})
     rows |> GearedWeb.Table.sort(table, columns) |> GearedWeb.Table.slice(table)
   end},
  # The first page of the waste list and of the sessions list.
  {"/waste", fn f -> Analytics.CostFlow.sessions(f, "no_commit_code", limit: 50) end},
  {"/sessions", fn f -> Geared.Analytics.SessionList.list(f, limit: 50) end},
  # The CSV export of all sessions of the window.
  {"/export/sessions",
   fn f ->
     rows = Geared.Analytics.SessionList.list(f).rows
     GearedWeb.Table.csv(GearedWeb.SessionsLive.columns(), rows)
   end},
  # The quadrant with one dot for each model, after a click on "Model".
  {"/outcomes (model dots)",
   fn f ->
     rows = f |> Analytics.outcomes() |> Map.fetch!(:rows)
     flows = Geared.Analytics.SlipFlow.flows(rows)
     models = Geared.Analytics.CostQuality.main_models(f, rows)
     Geared.Analytics.CostQuality.quadrant(rows, flows, :model, models)
   end},
  # The page loads the flow while the overview loads.
  {"/attention",
   fn f ->
     flow = Task.async(fn -> Geared.Analytics.AttentionFlow.flow(f) end)
     Analytics.overview(f)
     Task.await(flow, :infinity)
   end},
  # The page always shows the last 14 days of one person and 90 days of labels.
  {"/labels",
   fn f ->
     f = %{f | since: DateTime.add(f.until, -90 * 86_400)}
     Geared.Analytics.TurnLabels.agreement(f)
     Geared.Analytics.TurnLabels.recent(person)
   end},
  {"/context",
   fn f ->
     Geared.Analytics.Savings.estimates(f)
     Analytics.cost_by_type(f)
     Analytics.cost_by_thread(f)
     Analytics.cost_by_age(f)
     Analytics.context_by_tool(f)
     Analytics.skills(f)
     Analytics.teams(:all)
   end},
  {"/usage",
   fn f ->
     days = DateTime.diff(f.until, f.since, :day)
     Analytics.first_time()
     Analytics.headline(%{f | since: DateTime.add(f.since, -days * 86_400), until: f.since})
     Analytics.summary(f)
     Analytics.series(f, if(days <= 30, do: "day", else: "week"))
     Analytics.agents()
     Analytics.teams(:all)
   end},
  # The time until the two cards of `/usage` that load after the page
  # (`assign_async`) show too. As on the page, they start after the other
  # cards and run at the same time.
  {"/usage (all cards)",
   fn f ->
     days = DateTime.diff(f.until, f.since, :day)
     Analytics.first_time()
     Analytics.headline(%{f | since: DateTime.add(f.since, -days * 86_400), until: f.since})
     Analytics.summary(f)
     Analytics.series(f, if(days <= 30, do: "day", else: "week"))
     Analytics.agents()
     Analytics.teams(:all)

     Task.await_many(
       [
         Task.async(fn -> Analytics.Burn.burn(Map.put(f, :visible, []), f.until) end),
         Task.async(fn -> Analytics.ActivityCalendar.calendar(f) end)
       ],
       :infinity
     )
   end},
  # The two cards of `/usage` that load after the page (`assign_async`).
  {"/usage burn-up card", fn f -> Analytics.Burn.burn(Map.put(f, :visible, []), f.until) end},
  {"/usage calendar card", fn f -> Analytics.ActivityCalendar.calendar(f) end},
  # The changes page compares windows of 7, 14 or 28 days around a change.
  {"/changes",
   fn f ->
     days = min(DateTime.diff(f.until, f.since, :day), 28)
     at = DateTime.add(f.until, -days * 86_400)

     Geared.Annotations.Comparison.compare(
       %Geared.Annotations.Annotation{at: at},
       access,
       days,
       f.until
     )
   end},
  # The change impact reads up to 6 weeks on each side of a change. The
  # change is `days` before the end, at most 6 weeks.
  {"/changes (impact)",
   fn f ->
     days = min(DateTime.diff(f.until, f.since, :day), 42)
     at = DateTime.add(f.until, -days * 86_400)
     a = %Geared.Annotations.Annotation{id: 0, at: at, team: team}
     Geared.Annotations.Impact.estimate(a, access, [a], f.until)
   end},
  # The chart of parallel sessions on the people page, and the drivers
  # page, read the whole weeks of the window.
  {"/people (parallel)",
   fn f ->
     weeks = max(div(DateTime.diff(f.until, f.since, :day), 7), 1)
     rows = Geared.Analytics.Drivers.team_weeks(access, weeks, f.until)

     Geared.Analytics.Drivers.trend(
       for r <- rows, r.parallel && r.leverage, do: {r.parallel, r.leverage}
     )
   end},
  # The session comparison runs next to the team weeks, as in the LiveView.
  {"/drivers",
   fn f ->
     weeks = max(div(DateTime.diff(f.until, f.since, :day), 7), 1)
     sessions = Task.async(fn -> Geared.Analytics.SessionDrivers.table(f) end)

     access
     |> Geared.Analytics.Drivers.team_weeks(weeks, f.until)
     |> Geared.Analytics.Drivers.matrix()

     Task.await(sessions, :infinity)
   end},
  {"/permissions", fn f -> Analytics.permissions(f) end},
  {"/configs", fn f -> Analytics.configs(f) end},
  {"/health",
   fn f -> f |> Geared.Analytics.Health.rows() |> Geared.Analytics.Health.summary() end},
  # A lead: the person rows of every person of the view.
  {"/skills",
   fn f ->
     Geared.Analytics.Skills.page(Map.put(f, :visible, :all))
     Analytics.teams(:all)
   end},
  {"/sessions/:id", fn _f -> Analytics.session(session_id, access, 500, 0) end},
  {"digest", fn f -> Geared.Notify.Digest.build(nil, f.until) end}
]

pages = if only == [], do: pages, else: Enum.filter(pages, &(elem(&1, 0) in only))

# A query over the 15 s timeout of the repo fails the page, as in the app.
time = fn fun ->
  try do
    {us, _} = :timer.tc(fun)
    div(us, 1000)
  rescue
    e in DBConnection.ConnectionError -> {:fail, Exception.message(e)}
  end
end

queries? = env.("GEARED_BENCH_QUERIES", "") != ""
table = :ets.new(:bench_queries, [:public, :duplicate_bag])

:telemetry.attach(
  "bench-queries",
  [:geared, :repo, :query],
  fn _event, m, meta, _ ->
    ms =
      System.convert_time_unit(
        (m[:query_time] || 0) + (m[:decode_time] || 0),
        :native,
        :millisecond
      )

    :ets.insert(table, {ms, String.slice(meta.query, 0, 160)})
  end,
  nil
)

median = fn values ->
  case Enum.filter(values, &is_tuple/1) do
    [] -> values |> Enum.sort() |> Enum.at(div(length(values), 2))
    _ -> :fail
  end
end

IO.puts("| Page | " <> Enum.map_join(windows, " | ", &"#{&1} d") <> " |")
IO.puts("|---|" <> String.duplicate("---|", length(windows)))

for {page, fun} <- pages do
  cells =
    for days <- windows do
      now = DateTime.utc_now()
      filters = Map.merge(access, %{since: DateTime.add(now, -days * 86_400), until: now})
      if warmup?, do: time.(fn -> fun.(filters) end)
      :ets.delete_all_objects(table)
      result = median.(for _ <- 1..runs, do: time.(fn -> fun.(filters) end))

      if queries? do
        top =
          table
          |> :ets.tab2list()
          |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
          |> Enum.map(fn {sql, times} ->
            {Enum.sum(times), length(times), Enum.max(times), sql}
          end)
          |> Enum.sort(:desc)
          |> Enum.take(10)

        IO.puts("    #{page} #{days} d: #{inspect(result)} ms")

        for {ms, n, max, sql} <- top,
            do: IO.puts("      #{ms} ms x#{n} (max #{max} ms)  #{sql}")
      end

      result
    end

  IO.puts(
    "| #{page} | " <>
      Enum.map_join(cells, " | ", &if(&1 == :fail, do: "fails", else: "#{&1} ms")) <> " |"
  )
end
