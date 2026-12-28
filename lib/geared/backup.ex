defmodule Geared.Backup do
  @moduledoc "Offline restore and online backup for the server release."

  alias Geared.Operations.Backups

  def run do
    root = System.fetch_env!("GEARED_BACKUP_ROOT")
    dir = System.get_env("GEARED_BACKUP_DIR", Path.join(root, "backups"))
    key_path = Path.join(root, "secret_key_base")

    case System.fetch_env!("GEARED_BACKUP_ACTION") do
      "list" ->
        for name <- archives(dir), do: IO.puts(name)

      "verify" ->
        path = archive(dir)
        verify!(path, System.fetch_env!("GEARED_DATA_DIR"))

        if Path.dirname(Path.expand(path)) == Path.expand(dir) do
          Backups.record(path, "verified", System.system_time(:second))
        end

        IO.puts("The backup passed verification.")

      action ->
        File.mkdir_p!(dir)
        id = Base.url_encode64(:crypto.strong_rand_bytes(9))
        tmp = Path.join(dir, ".work-" <> id)
        File.mkdir!(tmp)

        try do
          case action do
            "backup" -> backup(tmp, dir, key_path, id)
            "restore" -> restore(tmp, dir, key_path)
          end
        after
          File.rm_rf!(tmp)
        end
    end
  end

  defp archives(dir), do: Path.wildcard(Path.join(dir, "geared-*.tar.gz")) |> Enum.sort(:desc)

  defp backup(tmp, dir, key_path, id) do
    started = System.monotonic_time(:millisecond)
    stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%dT%H%M%SZ")
    target = Path.join(dir, "geared-#{stamp}-#{id}.tar.gz")
    dump = Path.join(tmp, "database.dump")
    pg!("pg_dump", ["-Fc", "--no-acl", "-f", dump])
    pg!("pg_restore", ["--list", dump])
    key = secret()

    files =
      if not external_key?() and File.read(key_path) == {:ok, key} do
        File.write!(Path.join(tmp, "secret_key_base"), key)
        ["secret_key_base"]
      else
        []
      end

    manifest = %{
      format: 1,
      key: digest([key]),
      database: digest(File.stream!(dump, 65536)),
      bundled: files != []
    }

    File.write!(Path.join(tmp, "manifest.json"), JSON.encode!(manifest))
    archive = Path.join(tmp, "archive")
    command!("tar", ["-czf", archive, "-C", tmp, "manifest.json", "database.dump" | files])
    File.rename!(archive, target)
    Backups.record(target, "duration", System.monotonic_time(:millisecond) - started)
    IO.puts(target)
  end

  defp archive(dir) do
    path = System.fetch_env!("GEARED_ARCHIVE")
    archive = if Path.type(path) == :absolute, do: path, else: Path.join(dir, path)
    unless File.regular?(archive), do: raise("Cannot find the backup archive.")

    archive
  end

  defp restore(tmp, dir, key_path) do
    archive = archive(dir)

    occupied = """
    SELECT EXISTS (
      SELECT 1 FROM pg_namespace WHERE nspname NOT IN ('public', 'information_schema') AND nspname !~ '^pg_'
      UNION ALL SELECT 1 FROM pg_class WHERE relnamespace = 'public'::regnamespace
      UNION ALL SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace
      UNION ALL SELECT 1 FROM pg_type WHERE typnamespace = 'public'::regnamespace
    )
    """

    unless String.trim(pg!("psql", ["-XAt", "-c", occupied])) == "f" do
      raise "Restore requires an empty database."
    end

    {dump, bundled, key} = checked_dump!(archive, tmp)

    if bundled and not external_key?() do
      case File.write(key_path, key, [:exclusive]) do
        :ok ->
          :ok

        {:error, :eexist} ->
          if File.read!(key_path) != key,
            do: raise("Restore requires a fresh data volume or the original key.")

        {:error, _} ->
          raise "Cannot save the application key."
      end
    end

    pg!("pg_restore", [
      "--single-transaction",
      "--no-owner",
      "--no-acl",
      "--dbname",
      Geared.Repo.config()[:database],
      dump
    ])

    IO.puts("Restored the database. Start the server to apply pending migrations.")
  end

  def verify!(archive, tmp) do
    {dump, _, _} = checked_dump!(archive, tmp)
    command!("pg_restore", ["--file=/dev/null", dump])
    :ok
  end

  defp checked_dump!(archive, tmp) do
    %{"format" => 1, "key" => fingerprint, "database" => checksum, "bundled" => bundled} =
      extract(archive, "manifest.json") |> JSON.decode!()

    unless is_boolean(bundled), do: raise("Invalid backup manifest.")
    key = if bundled, do: extract(archive, "secret_key_base"), else: secret()
    unless digest([key]) == fingerprint, do: raise("Supply the original SECRET_KEY_BASE.")

    if external_key?() and secret() != key,
      do: raise("The configured key differs from the backup.")

    dump = Path.join(tmp, "database.dump")
    command!("tar", ["-xOzf", archive, "database.dump"], into: File.stream!(dump))

    unless digest(File.stream!(dump, 65536)) == checksum,
      do: raise("The database checksum differs.")

    {dump, bundled, key}
  end

  defp external_key?,
    do:
      Enum.any?(
        ["SECRET_KEY_BASE", "SECRET_KEY_BASE_FILE"],
        &(System.get_env(&1) not in [nil, ""])
      )

  defp secret,
    do: Application.fetch_env!(:geared, GearedWeb.Endpoint) |> Keyword.fetch!(:secret_key_base)

  defp extract(archive, name), do: command!("tar", ["-xOzf", archive, name])

  defp digest(chunks) do
    chunks
    |> Enum.reduce(:crypto.hash_init(:sha256), fn chunk, ctx ->
      :crypto.hash_update(ctx, chunk)
    end)
    |> :crypto.hash_final()
    |> Base.encode16()
  end

  defp pg!(program, args) do
    config = Geared.Repo.config()
    ssl = config[:ssl]

    ca =
      case ssl do
        true -> "/etc/ssl/certs/ca-certificates.crt"
        opts when is_list(opts) -> to_string(Keyword.fetch!(opts, :cacertfile))
        _ -> nil
      end

    env = [
      {"PGHOST", config[:hostname]},
      {"PGPORT", to_string(config[:port] || 5432)},
      {"PGUSER", config[:username]},
      {"PGPASSWORD", config[:password]},
      {"PGDATABASE", config[:database]},
      {"PGSSLMODE", if(ssl, do: "verify-full", else: "disable")},
      {"PGSSLROOTCERT", ca}
    ]

    command!(program, args, env: env)
  end

  defp command!(program, args, opts \\ []) do
    case System.cmd(program, args, opts) do
      {output, 0} -> output
      {_, code} -> raise "#{program} failed with status #{code}."
    end
  end
end
