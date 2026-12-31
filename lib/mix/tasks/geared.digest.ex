defmodule Mix.Tasks.Geared.Digest do
  @shortdoc "Prints the weekly digest as plain text"

  @moduledoc """
  Prints the digest of the 7 days to the newest event, for one team or for
  the whole org. It sends nothing.

      mix geared.digest [--team NAME]
  """

  use Mix.Task

  @switches [team: :string]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Geared.Mix.start_without_schedulers()

    opts[:team]
    |> Geared.Notify.digest()
    |> Geared.Notify.Digest.text()
    |> Mix.shell().info()
  end
end
