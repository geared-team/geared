defmodule Geared.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application
  require Logger

  @impl true
  def start(_type, _args) do
    children =
      storage_children() ++
        [
          GearedWeb.Telemetry,
          Geared.Analytics.FindingReport,
          Geared.Repo,
          {DNSCluster, query: Application.get_env(:geared, :dns_cluster_query) || :ignore},
          {Phoenix.PubSub, name: Geared.PubSub},
          {Task.Supervisor, name: Geared.TaskSupervisor},
          # After the Repo and the task supervisor and before the Endpoint, so at
          # shutdown the Endpoint stops first and the buffer stores what it holds
          # while the Repo still runs.
          Geared.Ingest.Buffer,
          Geared.Notify.Scheduler,
          Geared.Retention,
          Geared.Rollups.Worker,
          {GearedWeb.AttentionReport,
           repo: Geared.Rollups.Worker.Repo,
           enabled:
             Keyword.get(Application.get_env(:geared, Geared.Rollups.Worker, []), :enabled, true)},
          Geared.Outcomes.Scheduler,
          GearedWeb.LoginLimit,
          GearedWeb.Endpoint,
          Supervisor.child_spec({Task, &boot_steps/0}, id: :boot_steps)
        ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Geared.Supervisor]

    Supervisor.start_link(children, opts)
  end

  if Application.compile_env(:geared, :cloud) do
    defp storage_children, do: GearedCloud.Storage.children()
  else
    defp storage_children, do: []
  end

  # The steps that read the database at boot. They run in a task after the
  # start, so a slow database delays them and does not stop the start. Each
  # step tries again until the database answers. The test configuration
  # turns them off, because the tests own the database connections.
  defp boot_steps do
    if Application.get_env(:geared, :boot_steps, true) do
      if email = Application.get_env(:geared, :admin_email),
        do: retry(fn -> Geared.Accounts.ensure_admin(email) end)

      unless Geared.Accounts.secure_setup?() do
        retry(&GearedWeb.FirstAdminController.log_link/0)
      end
    end
  end

  defp retry(step, wait \\ 1_000) do
    step.()
  rescue
    e in DBConnection.ConnectionError ->
      Logger.warning("The database does not answer yet: #{Exception.message(e)}")
      Process.sleep(wait)
      retry(step, min(wait * 2, 30_000))
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    GearedWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
