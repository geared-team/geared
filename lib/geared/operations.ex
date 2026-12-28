defmodule Geared.Operations do
  @moduledoc "Health checks and instance statistics for administrators."

  import Ecto.Query
  alias Geared.Accounts.IngestToken
  alias Geared.Operations.Local
  alias Geared.{Integrations, Outcomes, Repo, Rollups}

  def exclusive(worker, run) do
    job =
      case worker do
        Geared.Retention -> "retention"
        Geared.Outcomes.Scheduler -> "github"
      end

    task = fn -> Geared.Operations.History.track(job, run) end

    case :global.trans({worker_lock(worker), self()}, task, [node() | Node.list()], 0) do
      :aborted -> :busy
      result -> result
    end
  end

  if Application.compile_env(:geared, :cloud) do
    defp worker_lock(worker), do: if(id = Geared.Tenant.id(), do: {worker, id}, else: worker)
    defp tenants_ready?, do: GearedCloud.TenantMigrations.ready?()
  else
    defp worker_lock(worker), do: worker
    defp tenants_ready?, do: true
  end

  @doc "Check the release migrations and the initial state without waiting for the backfill."
  def ready? do
    versions =
      for path <- Repo.migration_paths(),
          file <- File.ls!(path),
          {version, "_" <> _} <- [Integer.parse(file)],
          uniq: true,
          do: version

    applied =
      from m in "schema_migrations",
        where: m.version in ^versions,
        select: count(m.version, :distinct)

    ready = from s in Rollups.State.current(), where: subquery(applied) == ^length(versions)

    versions != [] and Repo.exists?(ready, timeout: 1_000, queue: false, log: false) and
      tenants_ready?()
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError, RuntimeError, File.Error] -> false
  catch
    :exit, _ -> false
  end

  def cli_version, do: GearedWeb.ClientController.latest()["version"]

  def compare_versions(current, available) do
    with true <- is_binary(current) and is_binary(available),
         {:ok, running} <- Version.parse(String.replace_prefix(current, "v", "")),
         {:ok, target} <- Version.parse(String.replace_prefix(available, "v", "")) do
      Version.compare(running, target)
    else
      _ -> :unknown
    end
  end

  def device_versions(available) do
    latest =
      from d in "session_devices",
        where: d.source == "hook" and not like(d.device_key, "host:%"),
        distinct: d.device_key,
        order_by: [desc: d.time, desc: d.received_at, desc: d.id],
        select: %{client_version: d.client_version}

    from(d in subquery(latest), group_by: d.client_version, select: {d.client_version, count()})
    |> Repo.all()
    |> Enum.reduce(%{total: 0, outdated: 0, unknown: 0}, fn {version, count}, acc ->
      acc = %{acc | total: acc.total + count}

      case compare_versions(version, available) do
        :lt -> %{acc | outdated: acc.outdated + count}
        :unknown -> %{acc | unknown: acc.unknown + count}
        _ -> acc
      end
    end)
  end

  def cli_queues do
    latest =
      from d in "session_devices",
        where: d.source == "hook" and not like(d.device_key, "host:%"),
        distinct: d.device_key,
        order_by: [desc: d.received_at, desc: d.id],
        select: %{
          id: d.device_key,
          hostname: d.hostname,
          received: d.received_at,
          snapshot: type(d.queue_snapshot, :map),
          error: d.error_code,
          error_at: d.error_at
        }

    from(d in subquery(latest),
      where: not is_nil(d.snapshot) or not is_nil(d.error),
      order_by: [desc: d.received]
    )
    |> Repo.all()
  end

  def database_security do
    sql = """
    SELECT ssl, version, current_setting('is_superuser')::boolean,
           has_schema_privilege(current_user, 'public', 'CREATE')
    FROM pg_stat_ssl WHERE pid = pg_backend_pid()
    """

    with {:ok, %{rows: [[ssl, version, superuser, create]]}} <- Repo.query(sql, [], log: false) do
      %{
        client_tls: Repo.config()[:ssl] not in [false, nil],
        backend_tls: if(ssl, do: version, else: :off),
        superuser: superuser,
        create_in_public: create
      }
    else
      _ -> :unknown
    end
  end

  def overview do
    {version, bytes} =
      Repo.one!(
        from d in "pg_database",
          where: d.datname == fragment("current_database()"),
          select:
            {fragment("current_setting('server_version')"),
             fragment("pg_database_size(current_database())")}
      )

    %{
      postgres: version,
      db_size_bytes: bytes,
      disk: Local.disk(System.get_env("GEARED_DATA_DIR", ".")),
      app_version: to_string(Application.spec(:geared, :vsn)),
      available_version: System.get_env("GEARED_AVAILABLE_VERSION"),
      devices: device_versions(cli_version()),
      retention: Geared.Retention.raw_days(),
      last_backup: Local.last_backup(Geared.Operations.Backups.directory())
    }
  end

  def connections do
    slack = Repo.exists?(from s in "notify_settings", where: not is_nil(s.slack_webhook))
    %{slack: slack, smtp: Integrations.status(:smtp), github: Integrations.status(:github)}
  end

  def status do
    latest_payload =
      from p in Geared.Ingest.Payload, select: type(max(p.inserted_at), :naive_datetime_usec)

    latest_hook =
      from d in "session_devices", where: d.source == "hook", select: max(d.received_at)

    queued = from q in "rollup_queue", select: count(q.session_id, :distinct)

    {bytes, payload, device, sessions, changes} =
      from(c in "rollup_changes",
        select:
          {fragment("pg_database_size(current_database())"), subquery(latest_payload),
           subquery(latest_hook), subquery(queued), count()}
      )
      |> Repo.one!()

    cli = cli_version()
    {uptime, _} = :erlang.statistics(:wall_clock)

    %{
      app_version: to_string(Application.spec(:geared, :vsn)),
      available_version: System.get_env("GEARED_AVAILABLE_VERSION"),
      cli_version: cli,
      devices: device_versions(cli),
      last_payload_at: payload,
      last_hook_device_at: device,
      queued_sessions: sessions,
      queued_changes: changes,
      disk: Local.disk(System.get_env("GEARED_DATA_DIR", ".")),
      last_backup: Local.last_backup(Geared.Operations.Backups.directory()),
      certificate: Local.certificate(System.get_env("GEARED_TLS_CERT_FILE")),
      smtp: Integrations.status(:smtp),
      github: Integrations.status(:github),
      scheduled_sync: Outcomes.Scheduler.last_run(),
      last_pull_request_at: Outcomes.last_synced_at(),
      db_size_bytes: bytes,
      database_security: database_security(),
      active_tokens: Repo.aggregate(from(t in IngestToken, where: is_nil(t.revoked_at)), :count),
      rollups: Map.put(Rollups.status(), :backfill_before, Rollups.backfill_before()),
      vm: %{
        memory_bytes: :erlang.memory(:total),
        process_count: :erlang.system_info(:process_count),
        uptime_seconds: div(uptime, 1_000)
      }
    }
  end
end
