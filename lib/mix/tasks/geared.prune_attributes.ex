defmodule Mix.Tasks.Geared.PruneAttributes do
  @shortdoc "Removes the stored attributes that are not on the allowlist"

  @moduledoc """
  Removes from the rows and payloads that Geared stored before the
  attribute allowlist (`Geared.Ingest.Attributes`) the attributes that are
  not on the list, and the error message of `api_error` rows. It rewrites
  most OpenTelemetry rows, so run it when the load is low.

      mix geared.prune_attributes
  """

  use Mix.Task

  @impl true
  def run(_args) do
    Mix.Task.run("app.config")
    Application.put_env(:geared, Geared.Notify.Scheduler, enabled: false)
    Application.put_env(:geared, Geared.Outcomes.Scheduler, enabled: false)
    Mix.Task.run("app.start")

    counts = Geared.Ingest.prune_stored()

    Mix.shell().info(
      "Changed #{counts.events} events, #{counts.metric_points} metric points and #{counts.otlp_payloads} payloads."
    )
  end
end
