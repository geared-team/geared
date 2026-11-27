defmodule Geared.Outcomes.Scheduler do
  @moduledoc """
  Reads GitHub every hour, as the "Sync with GitHub" button of the outcomes
  page does: `Geared.Outcomes.sync/1`, then
  `Geared.Outcomes.Deployments.sync/1`. It runs only with a GitHub token
  (`GEARED_GITHUB_TOKEN`).

  `config :geared, Geared.Outcomes.Scheduler, enabled: false` turns it off.
  `GEARED_GITHUB_SYNC=off` sets that, and the test configuration does it.
  """

  use GenServer
  require Logger

  alias Geared.Outcomes

  def start_link(opts) do
    opts = Keyword.merge(Application.get_env(:geared, __MODULE__, []), opts)

    if run?(opts, Outcomes.GitHub.token()),
      do: GenServer.start_link(__MODULE__, opts, name: __MODULE__),
      else: :ignore
  end

  @doc "Whether the scheduled sync runs: it is not turned off and a GitHub token is set."
  def run?(opts, token), do: Keyword.get(opts, :enabled, true) and is_binary(token)

  @impl true
  def init(opts) do
    interval = Keyword.get(opts, :interval, :timer.hours(1))
    Process.send_after(self(), :tick, Keyword.get(opts, :first_run, :timer.minutes(1)))
    {:ok, interval}
  end

  @impl true
  def handle_info(:tick, interval) do
    try do
      Outcomes.sync()
      Outcomes.Deployments.sync()
    rescue
      e -> Logger.error("Geared.Outcomes.Scheduler failed: #{Exception.message(e)}")
    end

    Process.send_after(self(), :tick, interval)
    {:noreply, interval}
  end
end
