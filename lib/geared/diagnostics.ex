defmodule Geared.Diagnostics do
  @moduledoc "Read-only checks for the server release."

  alias Geared.{Operations, Repo, Retention}

  def validate! do
    endpoint = Application.fetch_env!(:geared, GearedWeb.Endpoint)
    db = Repo.config()

    unless byte_size(endpoint[:secret_key_base]) >= 64 and
             endpoint[:url][:scheme] in ["http", "https"] and
             endpoint[:url][:port] in 1..65535 and endpoint[:http][:port] in 1..65535 and
             db[:hostname] not in [nil, ""] and db[:database] not in [nil, ""] and
             (db[:port] || 5432) in 1..65535 and is_integer(db[:pool_size]) and db[:pool_size] > 0 do
      raise "Invalid server configuration."
    end

    :ok
  end

  def report(task) do
    if Operations.ready?() do
      status = Operations.status()
      report = support(status)

      case task do
        :support_bundle ->
          report

        :doctor_json ->
          Map.merge(
            report,
            Map.take(status, [
              :last_backup,
              :last_payload_at,
              :last_hook_device_at,
              :last_pull_request_at,
              :devices,
              :active_tokens,
              :rollups
            ])
          )
      end
    else
      %{ready: false}
    end
  end

  # Only fixed states and aggregate measurements can leave the server.
  def support(status) do
    security = status.database_security

    %{
      ready: true,
      database_bytes: status.db_size_bytes,
      database_tls: if(is_map(security), do: security.client_tls),
      database_superuser: if(is_map(security), do: security.superuser),
      disk_free_bytes:
        case status.disk do
          %{free_bytes: bytes} -> bytes
          _ -> nil
        end,
      backup_present: match?(%DateTime{}, status.last_backup),
      rollups_pending: status.rollups.pending?,
      queued_sessions: status.queued_sessions,
      queued_changes: status.queued_changes,
      smtp_configured: status.smtp in [:environment, :saved],
      github_configured: status.github in [:environment, :saved],
      uptime_seconds: status.vm.uptime_seconds,
      memory_bytes: status.vm.memory_bytes
    }
    |> Map.filter(fn {_, value} -> is_boolean(value) or is_integer(value) end)
    |> Map.put(:app_version, to_string(Application.spec(:geared, :vsn)))
  end

  def maintenance do
    status = Operations.status()

    %{
      recent: Operations.History.recent(10),
      retention_days: Retention.raw_days(),
      rollups: status.rollups,
      queued_sessions: status.queued_sessions,
      queued_changes: status.queued_changes,
      scheduled_sync: status.scheduled_sync,
      last_backup: status.last_backup
    }
  end
end
