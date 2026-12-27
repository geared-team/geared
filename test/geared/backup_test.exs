defmodule Geared.BackupTest do
  use ExUnit.Case, async: true

  @tag :tmp_dir
  test "verification rejects the wrong key and a changed dump before restore", %{tmp_dir: dir} do
    key = Application.fetch_env!(:geared, GearedWeb.Endpoint)[:secret_key_base]
    manifest = %{format: 1, bundled: false, key: digest(key), database: digest("original")}
    archive = Path.join(dir, "backup.tar.gz")

    for {metadata, message} <- [
          {%{manifest | key: digest("wrong key")}, ~r/original SECRET_KEY_BASE/},
          {manifest, ~r/database checksum/}
        ] do
      File.write!(Path.join(dir, "manifest.json"), JSON.encode!(metadata))
      File.write!(Path.join(dir, "database.dump"), "changed")
      {_, 0} = System.cmd("tar", ["-czf", archive, "-C", dir, "manifest.json", "database.dump"])
      assert_raise RuntimeError, message, fn -> Geared.Backup.verify!(archive, dir) end
    end
  end

  defp digest(data), do: :crypto.hash(:sha256, data) |> Base.encode16()
end
