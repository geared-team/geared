defmodule Geared.Ingest.BufferTest do
  use Geared.DataCase, async: true
  @moduletag :capture_log

  import Geared.Fixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias Geared.Activity.Event
  alias Geared.Ingest
  alias Geared.Ingest.{Buffer, Payload}

  defp item, do: Ingest.prepare("logs", otlp("claude_logs"), nil)

  # A buffer of this test only. `allow: false` keeps it out of the test's
  # database sandbox, so its store fails as with a database that is down.
  defp start_buffer(opts) do
    {allow, opts} = Keyword.pop(opts, :allow, true)
    name = :"buffer_#{System.unique_integer([:positive])}"
    opts = Keyword.merge([name: name, enabled: true, flush_ms: 60_000], opts)
    pid = start_supervised!({Buffer, opts})
    if allow, do: Sandbox.allow(Repo, self(), pid)
    name
  end

  test "a push stores the body in the background, with its rows" do
    buffer = start_buffer(batch_rows: 1)
    expected = length(item().rows)

    assert :ok = Buffer.push(buffer, item())
    # The push started the flush task. flush/1 waits for it.
    assert :ok = Buffer.flush(buffer)

    assert Repo.aggregate(Payload, :count) == 1
    assert Repo.aggregate(Event, :count) == expected
  end

  test "a full buffer refuses the next body" do
    buffer = start_buffer(max_rows: 1)

    assert :ok = Buffer.push(buffer, item())
    assert {:error, :full} = Buffer.push(buffer, item())
  end

  test "a failed flush keeps the bodies, and the next flush stores them" do
    buffer = start_buffer(allow: false)
    Buffer.push(buffer, item())

    assert {:error, _} = Buffer.flush(buffer)
    assert Repo.aggregate(Payload, :count) == 0

    Sandbox.allow(Repo, self(), GenServer.whereis(buffer))
    assert :ok = Buffer.flush(buffer)
    assert Repo.aggregate(Payload, :count) == 1
  end

  test "a stop stores what the buffer holds" do
    buffer = start_buffer([])
    Buffer.push(buffer, item())
    Buffer.push(buffer, item())

    stop_supervised!(buffer)

    assert Repo.aggregate(Payload, :count) == 2
  end

  test "one bad body in a batch does not lose the others" do
    good = item()
    bad = %{good | rows: [%{hd(good.rows) | time: nil, source_key: nil}]}

    assert :ok = Ingest.store([good, bad])

    # Both payloads stay. Only the good body has rows.
    assert Repo.aggregate(Payload, :count) == 2
    assert Repo.aggregate(Event, :count) == length(good.rows)
  end
end
