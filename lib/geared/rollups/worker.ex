defmodule Geared.Rollups.Worker do
  @moduledoc """
  The one process that writes rollup rows (`Geared.Rollups`). Each tick
  refreshes the queued sessions, then builds one day of history while the
  backfill is not done.

  `config :geared, Geared.Rollups.Worker, enabled: false` turns it off. The
  test configuration does that: pages give the same result without the
  job, and tests call `Geared.Rollups.run/0` themselves.
  """

  use GenServer
  require Logger

  alias Geared.Rollups

  def start_link(opts) do
    opts = Keyword.merge(Application.get_env(:geared, __MODULE__, []), opts)

    if Keyword.get(opts, :enabled, true),
      do: GenServer.start_link(__MODULE__, opts, name: __MODULE__),
      else: :ignore
  end

  @impl true
  def init(opts) do
    interval = Keyword.get(opts, :interval, 2_000)
    Process.send_after(self(), :tick, interval)
    {:ok, interval}
  end

  @impl true
  def handle_info(:tick, interval) do
    next =
      try do
        Rollups.run()

        case Rollups.backfill() do
          :more -> 0
          :done -> interval
        end
      rescue
        e ->
          Logger.error("Geared.Rollups failed: #{Exception.message(e)}")
          interval
      end

    Process.send_after(self(), :tick, next)
    {:noreply, interval}
  end
end
