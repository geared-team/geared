defmodule Geared.OperationsTest do
  use Geared.DataCase, async: true

  alias Geared.Operations.Local
  alias Geared.{Accounts, Operations, Rollups}

  test "status counts only active tokens and omits their names and values" do
    {:ok, token, _} = Accounts.create_ingest_token(nil, %{name: "private label"})
    {:ok, _, revoked} = Accounts.create_ingest_token(nil, %{name: "revoked"})
    Accounts.revoke_ingest_token(revoked.id)

    status = Operations.status()
    assert status.active_tokens == 1
    assert status.db_size_bytes > 0
    refute inspect(status) =~ token
    refute inspect(status) =~ "private label"
  end

  test "status reports server receipt times and both rollup queues" do
    Repo.query!(
      "INSERT INTO otlp_payloads (signal, body, inserted_at) VALUES ('logs', '{}', '2026-01-01')"
    )

    Rollups.enqueue(["one", "two"])
    Rollups.enqueue(["one"])

    Repo.query!(
      "INSERT INTO rollup_changes (session_id, hour, kinds) VALUES ('one', now(), '{}')"
    )

    status = Operations.status()
    assert status.last_payload_at == ~N[2026-01-01 00:00:00.000000]
    assert status.queued_sessions == 2
    assert status.queued_changes == 1
    assert status.rollups.pending?
    assert status.scheduled_sync == :disabled
  end

  test "only the latest version of each installation counts, even after a delayed receipt" do
    Repo.query!("""
    INSERT INTO session_devices (session_id, agent, source, device_key, client_version, time, received_at)
    VALUES ('a', 'codex', 'hook', 'one', '1.9.0', '2026-01-01', '2026-01-03'),
           ('b', 'claude', 'hook', 'one', '1.10.0+local', '2026-01-02', '2026-01-02'),
           ('a', 'codex', 'hook', 'two', '1.10.0-rc.1', '2026-01-01', '2026-01-01'),
           ('a', 'codex', 'hook', 'three', NULL, '2026-01-01', '2026-01-01'),
           ('a', 'codex', 'otel', 'host:mac', NULL, '2026-01-01', '2026-01-05')
    """)

    assert Operations.device_versions("1.10.0") == %{total: 3, outdated: 1, unknown: 1}
    assert Operations.device_versions(nil) == %{total: 3, outdated: 0, unknown: 3}
    assert Operations.status().last_hook_device_at == ~N[2026-01-03 00:00:00.000000]
  end

  @tag :tmp_dir
  test "backup time uses the latest nonempty regular archive", %{tmp_dir: dir} do
    File.mkdir!(Path.join(dir, "folder.tar.gz"))
    File.write!(Path.join(dir, "empty.tar.gz"), "")
    File.write!(Path.join(dir, "incomplete.tar.gz.tmp"), "partial")
    assert Local.last_backup(dir) == :none

    for {name, time} <- [{"z.tar.gz", 100}, {"a.tar.gz", 200}] do
      path = Path.join(dir, name)
      File.write!(path, "archive")
      File.touch!(path, time)
    end

    assert Local.last_backup(dir) == DateTime.from_unix!(200)
    assert %{free_bytes: free, total_bytes: total} = Local.disk(dir)
    assert total > 0 and free <= total
    assert Local.disk(Path.join(dir, "missing")) == :unavailable
  end

  @tag :tmp_dir
  test "certificate dates come from a local certificate", %{tmp_dir: dir} do
    path = Path.join(dir, "cert.pem")
    File.write!(path, "invalid")
    assert Local.certificate(path) == :unavailable

    %{cert: der} =
      :public_key.pkix_test_root_cert(~c"localhost", validity: {{2020, 1, 1}, {2021, 1, 1}})

    File.write!(path, :public_key.pem_encode([{:Certificate, der, :not_encrypted}]))
    assert %{state: :expired, expires_at: expires} = Local.certificate(path)
    assert DateTime.to_date(expires) == ~D[2021-01-01]
  end
end
