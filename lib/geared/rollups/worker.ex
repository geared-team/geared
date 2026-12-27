defmodule Geared.Rollups.Worker do
  @moduledoc """
  The one process that writes rollup rows (`Geared.Rollups`). Each tick
  upgrades stored rows after a change of the definitions
  (`Geared.Rollups.upgrade/0`), queues the sessions with estimated or missing costs
  after a price change
  (`Geared.Rollups.reprice/0`), refreshes the queued sessions, then builds
  one day of history while the backfill is not done.

  `config :geared, Geared.Rollups.Worker, enabled: false` turns it off. The
  test configuration does that so tests can control the refresh boundary.

  The worker sends public queries through its own small pool of `Geared.Repo`
  with no query timeout. One day of history on a large install can take
  longer than the default timeout of 15 s, and a timeout would make the
  worker build the same day again on every tick.
  """

  use GenServer
  require Logger

  alias Geared.{Repo, Rollups, Tenant}

  def start_link(opts) do
    opts = Keyword.merge(Application.get_env(:geared, __MODULE__, []), opts)

    if Keyword.get(opts, :enabled, true),
      do: GenServer.start_link(__MODULE__, opts, name: __MODULE__),
      else: :ignore
  end

  @impl true
  def init(opts) do
    {:ok, _} = Repo.start_link(name: __MODULE__.Repo, pool_size: 2, timeout: :infinity)
    interval = Keyword.get(opts, :interval, 2_000)
    Process.send_after(self(), :tick, interval)
    {:ok, {interval, %{}}}
  end

  @batch_size 16

  @impl true
  def handle_info(:tick, {interval, due}) do
    deadlines =
      each(__MODULE__.Repo, fn ->
        id = Tenant.id()
        now = System.monotonic_time(:millisecond)
        deadline = Map.get(due, id, now)

        if deadline <= now do
          delay = refresh(interval)
          {id, System.monotonic_time(:millisecond) + delay}
        else
          {id, deadline}
        end
      end)

    now = System.monotonic_time(:millisecond)
    deadlines = Map.new(deadlines)
    next = Enum.min(Map.values(deadlines), fn -> now + interval end)
    Process.send_after(self(), :tick, max(next - now, 0))
    {:noreply, {interval, deadlines}}
  end

  @doc "Use the rollup pool only for the original organization."
  def each(public_repo, fun) do
    Tenant.each(fn ->
      previous = Repo.get_dynamic_repo()
      if is_nil(Tenant.id()), do: Repo.put_dynamic_repo(public_repo)

      try do
        fun.()
      after
        Repo.put_dynamic_repo(previous)
      end
    end)
  end

  defp refresh(interval) do
    started = System.monotonic_time(:millisecond)
    upgraded = Rollups.upgrade()
    Rollups.initialize_signals()
    Rollups.reprice()
    count = Rollups.run(@batch_size)
    backfill = Rollups.backfill()
    if count > 0 or backfill == :more or upgraded, do: Geared.Activity.broadcast(:rollups)

    if count == @batch_size,
      do: 0,
      else: next_tick(backfill, System.monotonic_time(:millisecond) - started, interval)
  rescue
    e ->
      Logger.error("Geared.Rollups failed: #{Exception.message(e)}")
      interval
  end

  @doc """
  The wait before the next tick: as long as the last tick took (at least
  1 s) while the backfill has more days, else the normal `interval`.
  """
  def next_tick(:more, took_ms, _interval), do: max(took_ms, 1_000)
  def next_tick(_done, _took_ms, interval), do: interval
end
