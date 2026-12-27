defmodule GearedWeb.AttentionReport do
  @moduledoc """
  Prepares the two common organization reports on the rollup pool.
  Readers can use the last complete report while the next one builds.
  """

  use GenServer
  require Logger

  alias Geared.{Accounts, Analytics}
  alias Geared.Analytics.{AttentionFlow, Overview, Query, Timing}
  alias GearedWeb.{DateRange, Freshness, PageAnswer}

  @interval :timer.minutes(5)
  @max_age 15 * 60

  def start_link(opts) do
    if Keyword.get(opts, :enabled, true),
      do: GenServer.start_link(__MODULE__, opts),
      else: :ignore
  end

  @impl true
  def init(opts) do
    repo = Keyword.fetch!(opts, :repo)
    :ets.new(__MODULE__, [:named_table, :protected])
    send(self(), :refresh)
    {:ok, repo}
  end

  @impl true
  def handle_info(:refresh, repo) do
    Geared.Rollups.Worker.each(repo, fn ->
      Enum.each(["30d", "7d"], &refresh/1)
    end)

    Process.send_after(self(), :refresh, @interval)
    {:noreply, repo}
  end

  defp refresh(period) do
    key = {Geared.Tenant.id(), period}

    {:ok, report} =
      Analytics.ReportSnapshot.read(
        fn ->
          now = DateTime.utc_now()
          range = DateRange.parse(%{}, period, now)

          # The first report can start before the rollup worker upgrades the stored spans.
          if range.data_until.at && Geared.Rollups.ready_for_reports?() do
            names = team_names()
            access = %{teams: :all, team_names: names, person: nil, agent: nil, visible: :all}
            filters = DateRange.filters(range, access, now: now)
            report = calculate(filters) |> Map.put(:flow, AttentionFlow.flow(filters))
            {:ok, {key, now, range, names, report}}
          else
            {:ok, nil}
          end
        end,
        limit_statement_time: true
      )

    if report, do: :ets.insert(__MODULE__, report), else: :ets.delete(__MODULE__, key)
  rescue
    error -> Logger.error("Attention report #{period} failed: #{Exception.message(error)}")
  end

  def cached(
        %{back: 0, key: key, data_until: %{at: %DateTime{}}} = range,
        %{teams: :all, agent: nil, person: nil, visible: :all} = access
      ) do
    key = {Geared.Tenant.id(), key}

    with [{^key, at, saved, names, report}] <- lookup(key),
         true <- DateTime.diff(DateTime.utc_now(), at) in 0..@max_age,
         true <- saved.from == range.from and saved.to == range.to,
         true <- DateTime.diff(range.ends_at, saved.ends_at) in 0..@max_age,
         true <- Map.get_lazy(access, :team_names, &team_names/0) == names do
      window = %{
        range
        | data_until: saved.data_until,
          ends_at: saved.ends_at,
          summaries: saved.summaries,
          stopped: saved.stopped
      }

      Map.merge(report, %{prepared_at: at, range: window})
    else
      _ -> nil
    end
  end

  def cached(_range, _access), do: nil

  defp team_names, do: if(Accounts.teams?(), do: Query.team_names(), else: %{})

  defp lookup(key) do
    :ets.lookup(__MODULE__, key)
  rescue
    ArgumentError -> []
  end

  def load(range, access) do
    cached(range, access) || live(range, access)
  end

  defp live(range, access) do
    filters = DateRange.filters(range, access)
    flow = Task.async(Geared.Tenant.wrap(fn -> AttentionFlow.flow(filters) end))
    report = calculate(filters)
    Map.merge(report, %{flow: Task.await(flow, :infinity), range: range, prepared_at: nil})
  end

  defp calculate(filters) do
    current = {filters.since, filters.until}
    previous = PageAnswer.previous(filters, &{&1.since, &1.until})
    times = Timing.human_seconds_windows(filters, Enum.reject([current, previous], &is_nil/1))
    human = Map.fetch!(times, current)

    %{
      human_hours: human.total / 3600,
      before: previous && Map.fetch!(times, previous).total / 3600,
      autonomous_deliveries: Overview.autonomous_deliveries(filters),
      supervision:
        if(filters.visible == :all, do: Analytics.supervision(filters, human), else: []),
      attention: Analytics.attention(filters),
      synced: Freshness.pull_requests()
    }
  end
end
