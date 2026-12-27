defmodule Geared.Operations.Local do
  @moduledoc "Read local server health without contacting other hosts."

  def last_backup(dir) do
    with {:ok, names} <- File.ls(dir) do
      times =
        for name <- names,
            String.ends_with?(name, ".tar.gz"),
            {:ok, %{type: :regular, size: size, mtime: time}} <-
              [File.lstat(Path.join(dir, name), time: :posix)],
            size > 0,
            do: time

      case Enum.max(times, fn -> nil end) do
        nil -> :none
        time -> DateTime.from_unix!(time)
      end
    else
      {:error, :enoent} -> :missing
      _ -> :unavailable
    end
  end

  def disk(path) do
    with {output, 0} <- command("df", ["-Pk", Path.expand(path)]),
         [_, total, free] <- Regex.run(~r/\s+(\d+)\s+\d+\s+(\d+)\s+\d+%\s+/, output) do
      %{total_bytes: String.to_integer(total) * 1024, free_bytes: String.to_integer(free) * 1024}
    else
      _ -> :unavailable
    end
  end

  def certificate(path) when path in [nil, ""], do: :unknown

  def certificate(path) do
    file = Path.expand(path)
    args = ["x509", "-noout", "-dates", "-dateopt", "iso_8601", "-in", file]

    with true <- File.regular?(file),
         {output, 0} <- command("openssl", args),
         ["notBefore=" <> start, "notAfter=" <> stop] <- String.split(output, "\n", trim: true),
         {:ok, first, _} <- DateTime.from_iso8601(start),
         {:ok, last, _} <- DateTime.from_iso8601(stop) do
      now = DateTime.utc_now()

      state =
        cond do
          DateTime.before?(now, first) -> :future
          DateTime.after?(now, last) -> :expired
          true -> :in_date
        end

      %{state: state, expires_at: last}
    else
      _ -> :unavailable
    end
  end

  defp command(name, args) do
    System.cmd(name, args, stderr_to_stdout: true, env: [{"LC_ALL", "C"}])
  rescue
    ErlangError -> :unavailable
  end
end
