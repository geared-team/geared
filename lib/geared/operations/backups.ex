defmodule Geared.Operations.Backups do
  @moduledoc "Read backup records without opening database dumps or application keys."
  require Logger

  def directory,
    do:
      System.get_env(
        "GEARED_BACKUP_DIR",
        Path.join(System.get_env("GEARED_DATA_DIR", "/var/lib/geared"), "backups")
      )

  def external_reports do
    dir = System.get_env("GEARED_BACKUP_REPORT_DIR", directory())

    %{
      offsite:
        report_time(Path.join(dir, "offsite.prom"), "geared_offsite_backup_timestamp_seconds"),
      restored:
        report_time(Path.join(dir, "restore.prom"), "geared_restore_test_timestamp_seconds")
    }
  end

  def history(dir \\ directory()) do
    case File.ls(dir) do
      {:ok, files} ->
        for name <- files,
            String.ends_with?(name, ".tar.gz"),
            path = Path.join(dir, name),
            {:ok, %{type: :regular, size: size, mtime: mtime}} <- [File.lstat(path, time: :posix)],
            size > 0 do
          %{
            name: name,
            bytes: size,
            time: DateTime.from_unix!(mtime),
            duration: record(path, "duration", size, mtime),
            verified: record(path, "verified", size, mtime)
          }
        end
        |> Enum.sort_by(& &1.time, {:desc, DateTime})

      {:error, :enoent} ->
        :missing

      _ ->
        :unavailable
    end
  end

  defp record(path, kind, bytes, time) do
    with {:ok, content} <- read_small(path <> "." <> kind),
         {:ok, [^bytes, ^time, value]}
         when is_integer(value) and value >= 0 and value <= 253_402_300_799 <-
           JSON.decode(content) do
      value
    else
      _ -> nil
    end
  end

  defp read_small(path) do
    case File.lstat(path) do
      {:ok, %{type: :regular, size: bytes}} when bytes < 256 -> File.read(path)
      _ -> :unavailable
    end
  end

  def record(path, kind, value) when kind in ["duration", "verified"] do
    %{size: size, mtime: time} = File.lstat!(path, time: :posix)
    target = path <> "." <> kind
    tmp = target <> "." <> Base.url_encode64(:crypto.strong_rand_bytes(8))
    File.write!(tmp, JSON.encode!([size, time, value]), [:exclusive])
    File.rename!(tmp, target)
  rescue
    File.Error -> Logger.warning("Could not record backup metadata.")
  end

  def report_time(path, metric) do
    with {:ok, data} <- read_small(path),
         [^metric, seconds] <- String.split(data),
         {time, ""} <- Integer.parse(seconds),
         {:ok, date} <- DateTime.from_unix(time) do
      date
    else
      _ -> nil
    end
  end
end
