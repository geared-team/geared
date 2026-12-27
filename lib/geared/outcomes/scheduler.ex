defmodule Geared.Outcomes.Scheduler do
  @moduledoc """
  Reads GitHub every hour, as the "Sync with GitHub" button of the
  delivery page does: `Geared.Outcomes.sync/1`. It runs when the organization configures a GitHub App or token.

  `config :geared, Geared.Outcomes.Scheduler, enabled: false` turns it off.
  `GEARED_GITHUB_SYNC=off` sets that, and the test configuration does it.
  """

  use GenServer
  require Logger

  alias Geared.Outcomes

  def start_link(opts) do
    opts = Keyword.merge(Application.get_env(:geared, __MODULE__, []), opts)

    if Keyword.get(opts, :enabled, true),
      do: GenServer.start_link(__MODULE__, opts, name: __MODULE__),
      else: :ignore
  end

  def last_run do
    :ets.lookup_element(__MODULE__, Geared.Tenant.id(), 2, :waiting)
  rescue
    ArgumentError ->
      if Application.get_env(:geared, __MODULE__, [])[:enabled] == false,
        do: :disabled,
        else: :unavailable
  end

  @impl true
  def init(opts) do
    :ets.new(__MODULE__, [:named_table, :protected])
    interval = Keyword.get(opts, :interval, :timer.hours(1))
    Process.send_after(self(), :tick, Keyword.get(opts, :first_run, :timer.minutes(1)))
    {:ok, interval}
  end

  @impl true
  def handle_info(:tick, interval) do
    Geared.Tenant.each(&sync/0)
    Process.send_after(self(), :tick, interval)
    {:noreply, interval}
  end

  defp sync do
    if Geared.Integrations.github_configured?() do
      Geared.Operations.exclusive(__MODULE__, fn ->
        %{errors: errors} = result = Outcomes.sync()
        record(length(errors))
        result
      end)
    end
  rescue
    e ->
      record(:failed)
      Logger.error("Geared.Outcomes.Scheduler failed: #{Exception.message(e)}")
  end

  defp record(result) do
    :ets.insert(__MODULE__, {Geared.Tenant.id(), {DateTime.utc_now(:second), result}})
  end
end
