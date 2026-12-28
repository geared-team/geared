defmodule Geared.Release do
  @moduledoc """
  Run migrations and administer the running release without Mix.
  """
  alias Geared.{Accounts, Diagnostics, Operations, Outcomes, Repo, Retention, Rollups}

  @app :geared

  @doc "Run a geared-server command on the running node."
  def server(task) when task in [:doctor_json, :support_bundle] do
    task |> Diagnostics.report() |> JSON.encode!() |> IO.puts()
  end

  def server(task) do
    unless task == :upgrade_check, do: require_ready!()

    case execute(task) do
      :busy ->
        raise "The job is busy. Try again later."

      :no_token ->
        raise "Configure a GitHub token before the sync."

      %{errors: count} = summary when count > 0 ->
        IO.inspect(summary)
        raise "The GitHub sync reported errors."

      :ok ->
        :ok

      result ->
        IO.inspect(result, pretty: true)
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] ->
      raise "The database operation failed."
  end

  defp require_ready! do
    unless Operations.ready?(), do: raise("Check the database connection and migrations.")
  end

  defp execute(:maintenance_status), do: Diagnostics.maintenance()
  defp execute(:status), do: Operations.status()

  defp execute(:admin_list) do
    case Accounts.list_admin_emails() do
      [] -> IO.puts("No admin accounts found.")
      emails -> Enum.each(emails, &IO.puts/1)
    end
  end

  defp execute(:admin_recover), do: execute({:admin_recover, nil})

  defp execute({:admin_recover, email}) do
    case Accounts.recover_admin(email) do
      {:ok, url} ->
        IO.puts(url)

      {:error, :no_admin} ->
        raise "No admin accounts found. On a new instance, run bin/setup."

      {:error, :multiple_admins} ->
        raise "Multiple admins found. Run admin list, then admin recover <email>."

      {:error, :not_admin} ->
        raise "Use the email address of an existing admin."
    end
  end

  defp execute({:person, action, email, token}) do
    result =
      case action do
        :preview -> Geared.PersonData.preview(email)
        :export -> Geared.PersonData.export(email)
        :delete -> Geared.PersonData.delete(email, token)
      end

    case result do
      {:ok, data} ->
        IO.puts(JSON.encode!(data))

      {:error, :invalid_email} ->
        raise "Use an exact telemetry email address."

      {:error, :conflicting_owners} ->
        raise "The data has conflicting owners."

      {:error, :invalid_confirmation} ->
        raise "Run person preview again and use its confirmation token."
    end
  end

  defp execute(:upgrade_check) do
    migrations =
      Ecto.Migrator.migrations(Repo, Repo.migration_paths(),
        skip_table_creation: true,
        migration_lock: false
      )

    if Enum.any?(migrations, &match?({:up, _, "** FILE NOT FOUND **"}, &1)) do
      raise "The database has migrations that this release does not include."
    end

    require_ready!()
    status = Operations.status()

    update =
      case Operations.compare_versions(status.app_version, status.available_version) do
        :lt -> :update_available
        :eq -> :current
        :gt -> :running_newer_version
        :unknown -> :unknown
      end

    status
    |> Map.take([:app_version, :available_version, :cli_version, :devices, :last_backup, :disk])
    |> Map.merge(%{update: update, applied_migrations: length(migrations)})
  end

  defp execute(:setup) do
    GearedWeb.FirstAdminController.log_link() || IO.puts("This instance already has users.")
  end

  defp execute(:retention_preview) do
    days = Retention.raw_days()

    cond do
      is_nil(days) ->
        :keep_all

      not Rollups.backfilled?() ->
        :backfill_running

      true ->
        %{
          raw_days: days,
          before: DateTime.add(DateTime.utc_now(), -days, :day),
          kept_event_kinds: Retention.kept_kinds()
        }
    end
  end

  defp execute(:retention_run) do
    Operations.exclusive(Retention, fn -> Retention.run(DateTime.utc_now()) end)
  end

  defp execute(:rollups_backfill) do
    case Operations.History.track("backfill", fn -> Rollups.backfill() end) do
      :busy ->
        :busy

      result ->
        Geared.Activity.broadcast(:rollups)
        %{result: result, backfill_before: Rollups.backfill_before()}
    end
  end

  defp execute(:github_sync) do
    Operations.exclusive(Outcomes.Scheduler, fn ->
      case Outcomes.sync() do
        %{errors: [{:github, :no_token}]} ->
          :no_token

        result ->
          %{fetched: result.fetched, errors: length(result.errors), capped: length(result.capped)}
      end
    end)
  end

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(
          repo,
          &Repo.migrate(&1, Repo.migration_paths(), :up, all: true)
        )
    end
  end

  # The first query of a release task waits in the pool queue while the
  # first connection opens, which can take 40 s or more on a small managed
  # database. The default queue limits drop it after a few seconds, so the
  # task fails. The pool drops a request that waited twice `queue_target`.
  # One connection attempt takes up to 120 s (`connect_timeout` and
  # `handshake_timeout` in `config/runtime.exs`), and the backoff before
  # the next attempt is up to 30 s, so 300 s covers two whole attempts.
  # Only the release tasks (migrate and rollback) get the longer wait: the
  # app keeps the default limits, so a page fails fast when the database
  # is down.
  defp patient(repo) do
    config = Application.get_env(@app, repo, [])
    patient = Keyword.merge(config, queue_target: 150_000, queue_interval: 300_000)
    Application.put_env(@app, repo, patient)
  end

  def rollback(repo, version) do
    load_app()

    {:ok, _, _} =
      Ecto.Migrator.with_repo(
        repo,
        &Ecto.Migrator.run(&1, Repo.migration_paths(), :down, to: version)
      )
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
    Enum.each(repos(), &patient/1)
  end
end
