defmodule Geared.Notify.Scheduler do
  @moduledoc """
  Calls `Geared.Notify.run/1` every 5 minutes. The state of what was sent is
  in Postgres, so this process keeps no state and a restart sends nothing
  twice.

  `config :geared, Geared.Notify.Scheduler, enabled: false` turns it off.
  The test configuration does that.
  """

  use GenServer
  require Logger

  def start_link(opts) do
    opts = Keyword.merge(Application.get_env(:geared, __MODULE__, []), opts)

    if Keyword.get(opts, :enabled, true),
      do: GenServer.start_link(__MODULE__, opts, name: __MODULE__),
      else: :ignore
  end

  @impl true
  def init(opts) do
    interval = Keyword.get(opts, :interval, :timer.minutes(5))
    Process.send_after(self(), :tick, Keyword.get(opts, :first_run, :timer.seconds(30)))
    {:ok, interval}
  end

  @impl true
  def handle_info(:tick, interval) do
    try do
      Geared.Tenant.each(fn ->
        Geared.Operations.History.track("notifications", fn ->
          Geared.Notify.run(DateTime.utc_now())
        end)
      end)
    rescue
      e -> Logger.error("Geared.Notify.run failed: #{Exception.message(e)}")
    end

    Process.send_after(self(), :tick, interval)
    {:noreply, interval}
  end
end
