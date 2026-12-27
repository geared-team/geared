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

    case :global.trans({worker, self()}, task, [node() | Node.list()], 0) do
      :aborted -> :busy
      result -> result
    end
  end

  @doc "Check the release migrations and the initial state without waiting for the backfill."
  def ready? do
    sql = """
    SELECT EXISTS (SELECT FROM rollup_state WHERE id = 1)
       AND NOT EXISTS (SELECT unnest($1::bigint[]) EXCEPT SELECT version FROM schema_migrations)
    """

    with {:ok, files} <- File.ls(Application.app_dir(:geared, "priv/repo/migrations")),
         [_ | _] = versions <- for(file <- files, {v, "_" <> _} <- [Integer.parse(file)], do: v),
         {:ok, %{rows: [[true]]}} <-
           Repo.query(sql, [versions], timeout: 1_000, queue: false, log: false) do
      true
    else
      _ -> false
    end
  rescue
    _ in [DBConnection.ConnectionError, RuntimeError] -> false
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
    Repo.query!("""
    SELECT client_version, count(*) FROM (
      SELECT DISTINCT ON (device_key) client_version
      FROM session_devices
      WHERE source = 'hook' AND device_key NOT LIKE 'host:%'
      ORDER BY device_key, time DESC, received_at DESC, id DESC
    ) latest GROUP BY client_version
    """).rows
    |> Enum.reduce(%{total: 0, outdated: 0, unknown: 0}, fn [version, count], acc ->
      acc = %{acc | total: acc.total + count}

      case compare_versions(version, available) do
        :lt -> %{acc | outdated: acc.outdated + count}
        :unknown -> %{acc | unknown: acc.unknown + count}
        _ -> acc
      end
    end)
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

  def status do
    %{rows: [[bytes]]} = Repo.query!("SELECT pg_database_size(current_database())")

    %{rows: [[payload, device, sessions, changes]]} =
      Repo.query!("""
      SELECT (SELECT max(inserted_at) FROM otlp_payloads),
             (SELECT max(received_at) FROM session_devices WHERE source = 'hook'),
             (SELECT count(DISTINCT session_id) FROM rollup_queue),
             (SELECT count(*) FROM rollup_changes)
      """)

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
      last_backup:
        Local.last_backup(System.get_env("GEARED_BACKUP_DIR", "/var/lib/geared/backups")),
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
