defmodule Mix.Tasks.Geared.Outcomes do
  @shortdoc "Reads the outcomes of agent pull requests from GitHub"

  @moduledoc """
  Reads the linked pull requests from GitHub, and the `Geared-Session`
  trailers in the repositories of `GEARED_GITHUB_REPOS`.

      mix geared.outcomes [--days 30]

  In a release, run `bin/geared rpc "Geared.Outcomes.sync()"` while the server runs.
  """

  use Mix.Task

  @switches [days: :integer]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")
    Logger.configure(level: :info)

    result = Geared.Outcomes.sync(opts)

    Mix.shell().info("""
    #{result.linked} linked pull requests, #{result.trailer_links} new links from trailers.
    Read #{result.fetched} pull requests from GitHub in #{result.milliseconds} ms.\
    """)

    for {url, reason} <- result.errors, do: Mix.shell().error("#{url}: #{inspect(reason)}")
  end
end
