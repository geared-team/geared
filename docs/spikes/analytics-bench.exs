# Use the isolated test database in analytics-study.md.
defmodule Geared.Study do
  alias Geared.{Analytics, Repo}
  alias Geared.Analytics.{Overview, Timing}
  alias GearedWeb.Leverage

  def query(_, times, meta, tid) do
    :ets.insert(
      tid,
      {make_ref(), :erlang.phash2({meta.query, meta.params}, 4_294_967_296), times.query_time,
       Map.get(times, :queue_time, 0)}
    )
  end

  def measure(name, fun) do
    tid = :ets.new(:calls, [:public])
    :ok = :telemetry.attach(__MODULE__, [:geared, :repo, :query], &__MODULE__.query/4, tid)

    try do
      {elapsed, result} = :timer.tc(fun)
      rows = :ets.tab2list(tid)

      sql_ms = fn idx ->
        System.convert_time_unit(Enum.sum_by(rows, &elem(&1, idx)), :native, :millisecond)
      end

      IO.inspect(
        {name, round(elapsed / 1000), length(rows), length(Enum.uniq_by(rows, &elem(&1, 1))),
         sql_ms.(2), sql_ms.(3)},
        label: "name,wall_ms,calls,unique,sql_ms,queue_ms"
      )

      result
    after
      :telemetry.detach(__MODULE__)
      :ets.delete(tid)
    end
  end

  def run do
    [[0]] =
      Repo.query!(
        "SELECT (SELECT count(*) FROM rollup_queue) + (SELECT count(*) FROM rollup_changes)"
      ).rows

    [[last]] = Repo.query!("SELECT max(time) FROM events").rows
    until = DateTime.new!(Date.add(NaiveDateTime.to_date(last), 1), ~T[00:00:00])

    filters = %{
      since: DateTime.add(until, -30, :day),
      until: until,
      teams: :all,
      person: nil,
      agent: nil,
      visible: :all,
      team_names: Analytics.Query.team_names()
    }

    IO.inspect({filters.since, filters.until})

    for table <-
          ~w(events metric_points session_hours session_days session_turns session_spans pull_requests) do
      [[n]] = Repo.query!("SELECT count(*) FROM " <> table, [], timeout: 60000).rows
      IO.inspect({table, n})
    end

    for i <- 1..3 do
      IO.puts("Run #{i}")
      overview = measure(:overview, fn -> Analytics.overview(filters) end)
      people = measure(:supervision, fn -> Analytics.supervision(filters) end)
      human = measure(:human, fn -> Timing.human_seconds(filters) end)
      spend = measure(:spend, fn -> Overview.total_spend(filters) end)
      delivered = measure(:delivered, fn -> Overview.delivery_rows(filters) end)
      total = overview.total
      true = total.deliveries == length(delivered)
      true = abs(total.spend - spend) < 0.005
      true = abs(total.human_hours - human.total / 3600) < 0.000001
      true = abs(total.human_hours - Enum.sum_by(people, & &1.human_hours)) < 0.000001

      IO.inspect(
        {length(people), total.deliveries, total.human_hours,
         Enum.sum_by(people, & &1.agent_hours), total.spend},
        label: "people,PRs,human_h,agent_h,USD"
      )

      measure(:last_seen, fn -> Geared.Activity.last_seen() end)
    end

    paths = [["/permissions"], ["/spend", "/waste"], ["/context"]]

    repeated =
      measure(:three_areas, fn ->
        for path <- paths, do: Leverage.area_findings(Analytics.findings(filters), path, %{})
      end)

    shared =
      measure(:shared, fn ->
        for path <- paths do
          {:ok, all} = Geared.Analytics.FindingReport.load(Geared.Accounts.Scope.open(), filters)
          Leverage.area_findings(all, path, %{})
        end
      end)

    true = repeated == shared
    IO.inspect(Enum.map(shared, &length/1), label: "equal area results")
  end
end

true =
  Mix.env() == :test and String.starts_with?(System.fetch_env!("MIX_TEST_PARTITION"), "study")

true = Geared.Repo.config()[:database] == System.fetch_env!("DBNAME")
Geared.Study.run()
