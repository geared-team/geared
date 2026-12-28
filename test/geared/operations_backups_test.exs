defmodule Geared.Operations.BackupsTest do
  use ExUnit.Case, async: true
  alias Geared.Operations.Backups

  @tag :tmp_dir
  test "an archive only carries verification for its recorded size and modification time", %{
    tmp_dir: dir
  } do
    path = Path.join(dir, "geared-test.tar.gz")
    File.write!(path, "sample")
    File.ln_s!(path, Path.join(dir, "link.tar.gz"))
    File.write!(Path.join(dir, "empty.tar.gz"), "")
    Backups.record(path, "verified", 1_700_000_000)
    assert [%{verified: 1_700_000_000, duration: nil}] = Backups.history(dir)
    File.write!(path, "replaced")
    assert [%{verified: nil}] = Backups.history(dir)
    File.write!(path <> ".verified", "unreadable")
    assert [%{verified: nil}] = Backups.history(dir)
  end

  @tag :tmp_dir
  test "an offsite copy cannot count as a restore test", %{tmp_dir: dir} do
    path = Path.join(dir, "offsite.prom")
    File.write!(path, "geared_offsite_backup_timestamp_seconds 1700000000\n")
    assert %DateTime{} = Backups.report_time(path, "geared_offsite_backup_timestamp_seconds")
    refute Backups.report_time(path, "geared_restore_test_timestamp_seconds")
  end
end
