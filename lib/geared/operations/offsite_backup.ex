defmodule Geared.Operations.OffsiteBackup do
  @moduledoc "Build a daily user crontab entry without accessing the backup host."

  @defaults %{
    source: "compose",
    directory: "/opt/geared",
    script: "/usr/local/bin/offsite-backup.sh",
    mount: "/mnt/vault",
    destination: "/mnt/vault/geared",
    recipients: "/etc/geared-backup/recipients",
    time: "02:15"
  }

  def defaults, do: Map.new(@defaults, fn {key, value} -> {Atom.to_string(key), value} end)

  def params(attrs) do
    for field <- Map.keys(@defaults), into: %{} do
      key = Atom.to_string(field)
      value = attrs[key]
      {key, if(is_binary(value), do: value, else: "")}
    end
  end

  def generate(attrs) do
    values = params(attrs)

    errors =
      for field <- Map.keys(@defaults),
          key = Atom.to_string(field),
          message = error(key, values[key], values),
          do: {field, {message, []}}

    if errors == [], do: {:ok, entry(values)}, else: {:error, errors}
  end

  defp error("source", source, _) do
    unless source in ["compose", "release"], do: "Select Docker Compose or a local release."
  end

  defp error("time", time, _) do
    unless time =~ ~r/\A(?:[01][0-9]|2[0-3]):[0-5][0-9]\z/, do: "Use a time from 00:00 to 23:59."
  end

  # The script path appears twice. Keep the complete line under 1,000 bytes.
  defp error(key, path, values) do
    cond do
      byte_size(path) > 140 or not Regex.match?(~r|\A(/[a-zA-Z0-9_.-]+)+\z|, path) or
          Enum.any?(String.split(path, "/"), &(&1 in [".", ".."])) ->
        "Use an absolute path of up to 140 characters without spaces or a final slash."

      key == "destination" and not String.starts_with?(path, values["mount"] <> "/") ->
        "Choose a directory under the mount point."

      true ->
        nil
    end
  end

  defp entry(values) do
    [hour, minute] = String.split(values["time"], ":")
    directory = values["directory"]

    {prefix, source} =
      case values["source"] do
        "compose" -> {"cd #{directory} && ", "compose"}
        "release" -> {"", directory}
      end

    """
    #{String.to_integer(minute)} #{String.to_integer(hour)} * * * export PATH=/usr/local/bin:/usr/bin:/bin && #{prefix}mountpoint -q #{values["mount"]} && flock -n #{values["script"]} #{values["script"]} #{values["destination"]} #{values["recipients"]} #{source}
    """
  end
end
