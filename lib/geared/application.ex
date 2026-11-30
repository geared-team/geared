defmodule Geared.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      GearedWeb.Telemetry,
      Geared.Repo,
      {DNSCluster, query: Application.get_env(:geared, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Geared.PubSub},
      {Task.Supervisor, name: Geared.TaskSupervisor},
      Geared.Notify.Scheduler,
      Geared.Retention,
      Geared.Rollups.Worker,
      Geared.Outcomes.Scheduler,
      GearedWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Geared.Supervisor]

    with {:ok, pid} <- Supervisor.start_link(children, opts) do
      if email = Application.get_env(:geared, :admin_email),
        do: Geared.Accounts.ensure_admin(email)

      GearedWeb.FirstAdminController.log_link()

      {:ok, pid}
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    GearedWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
