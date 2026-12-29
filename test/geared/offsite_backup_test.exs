defmodule Geared.Operations.OffsiteBackupTest do
  use ExUnit.Case, async: true
  alias Geared.Operations.OffsiteBackup

  test "Compose runs in the project directory and locks the script after the mount check" do
    assert {:ok, entry} = OffsiteBackup.generate(OffsiteBackup.defaults())

    assert entry ==
             "15 2 * * * export PATH=/usr/local/bin:/usr/bin:/bin && cd /opt/geared && " <>
               "mountpoint -q /mnt/vault && flock -n /usr/local/bin/offsite-backup.sh " <>
               "/usr/local/bin/offsite-backup.sh /mnt/vault/geared /etc/geared-backup/recipients compose\n"
  end

  test "rejects unsafe paths, cron syntax, invalid times and destinations outside the mount" do
    for field <- ~w(directory script mount destination recipients),
        path <- ["relative", "/x;y", "/x\nnew", "/x%", "/x/../y", "/x$(id)", "/a b", "/x/"] do
      params = Map.put(OffsiteBackup.defaults(), field, path)
      assert {:error, errors} = OffsiteBackup.generate(params)
      assert Keyword.has_key?(errors, String.to_existing_atom(field))
    end

    for {field, value} <- [
          {"time", "24:00"},
          {"time", "00:60"},
          {"time", "* *"},
          {"source", "fly"},
          {"destination", "/mnt/vault2/geared"},
          {"destination", "/mnt/vault"}
        ] do
      assert {:error, _} = OffsiteBackup.generate(Map.put(OffsiteBackup.defaults(), field, value))
    end
  end
end
