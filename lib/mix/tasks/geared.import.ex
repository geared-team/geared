defmodule Mix.Tasks.Geared.Import do
  @shortdoc "Imports local Claude Code and Codex transcripts"

  @moduledoc """
  Imports the transcripts that Claude Code and Codex write on this machine.

      mix geared.import [--days 30] [--team NAME] [--claude-dir DIR] [--codex-dir DIR]

  Geared keeps lengths, counts and command prefixes, never prompt text or
  tool output. A session that already has OpenTelemetry data is not imported,
  and a second run inserts nothing new.

  In a release, run `bin/geared rpc "Geared.Import.run()"` while the server runs.
  """

  use Mix.Task

  @switches [days: :integer, team: :string, claude_dir: :string, codex_dir: :string]

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: @switches)
    Mix.Task.run("app.start")
    Logger.configure(level: :info)

    result = Geared.Import.run(opts)

    Mix.shell().info("""
    Read #{result.files_read} of #{result.files} files in #{result.milliseconds} ms.
    Imported #{result.rows_inserted} rows from #{result.sessions} sessions.
    Skipped #{result.sessions_with_otel} sessions that already have OpenTelemetry data.\
    """)
  end
end
