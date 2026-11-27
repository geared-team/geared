defmodule Mix.Tasks.Geared.Outcomes do
  @shortdoc "Reads the outcomes of agent pull requests from GitHub"

  @moduledoc """
  Finds the pull requests of agent commits, then reads the linked pull
  requests from GitHub. Then finds the agent commits that reached the
  default branch without a pull request, and reads production deployments.

      mix geared.outcomes [--days 30]

  In a release, run `bin/geared rpc "Geared.Outcomes.sync(); Geared.Outcomes.Deployments.sync()"`
  while the server runs.
  """

  use Mix.Task

  @switches [days: :integer]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    # This task syncs once, so the scheduled sync does not also run.
    Application.put_env(:geared, Geared.Outcomes.Scheduler, enabled: false)
    Mix.Task.run("app.start")
    Logger.configure(level: :info)

    result = Geared.Outcomes.sync(opts)
    deliveries = Geared.Outcomes.Deployments.sync()

    Mix.shell().info("""
    #{result.linked} linked pull requests, #{result.commit_links} new links from agent commits.
    Read #{result.fetched} pull requests from GitHub in #{result.milliseconds} ms.
    #{deliveries.direct} direct pushes and #{deliveries.deployments} production deployments in #{deliveries.repos} repositories, read in #{deliveries.milliseconds} ms.\
    """)

    for {url, reason} <- result.errors ++ deliveries.errors,
        do: Mix.shell().error("#{url}: #{inspect(reason)}")
  end
end
