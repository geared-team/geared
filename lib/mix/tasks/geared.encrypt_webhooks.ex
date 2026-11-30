defmodule Mix.Tasks.Geared.EncryptWebhooks do
  @shortdoc "Encrypts the Slack webhooks that are still plain URLs"

  @moduledoc """
  Encrypts each Slack webhook that Geared stored as a plain URL before
  webhooks were encrypted. Run it once after the upgrade. A second run
  changes nothing.

      mix geared.encrypt_webhooks
  """

  use Mix.Task

  @impl true
  def run(_args) do
    Mix.Task.run("app.config")
    Application.put_env(:geared, Geared.Notify.Scheduler, enabled: false)
    Application.put_env(:geared, Geared.Outcomes.Scheduler, enabled: false)
    Mix.Task.run("app.start")

    Mix.shell().info("Encrypted #{Geared.Notify.encrypt_webhooks()} webhooks.")
  end
end
