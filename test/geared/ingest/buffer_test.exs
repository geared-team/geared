defmodule Geared.Ingest.BufferTest do
  use Geared.DataCase, async: true
  @moduletag :capture_log

  import Ecto.Query

  import Geared.Fixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias Geared.Activity.Event
  alias Geared.Ingest
  alias Geared.Ingest.{Buffer, Payload}

  defp item, do: Ingest.prepare("logs", otlp("claude_logs"), %{})

  # A buffer of this test only, in the test's database sandbox.
  defp start_buffer(opts) do
    name = :"buffer_#{System.unique_integer([:positive])}"
    opts = Keyword.merge([name: name, enabled: true, flush_ms: 60_000], opts)
    pid = start_supervised!({Buffer, opts})
    Sandbox.allow(Repo, self(), pid)
    name
  end

  # Send a call without blocking the test that controls the flush.
  defp push(buffer, item),
    do: :gen_server.send_request(buffer, {:push, Map.put(item, :tenant, Geared.Tenant.id())})

  defp reply(request), do: :gen_server.wait_response(request, 0)

  test "a push waits for the background task to store the body and its rows" do
    buffer = start_buffer(batch_rows: 1)
    expected = length(item().rows)

    assert :ok = Buffer.push(buffer, item())

    assert Repo.aggregate(Payload, :count) == 1
    assert Repo.aggregate(Event, :count) == expected
  end

  test "the buffer counts the incoming rows and accepts an exact fit" do
    buffer = start_buffer(max_rows: 2)
    one = Ingest.prepare("logs", request_log("one"), %{})
    two = Ingest.prepare("logs", request_log("two"), %{})
    first = push(buffer, one)
    assert [_, _ | _] = item().rows
    assert {:error, :full} = Buffer.push(buffer, item())
    second = push(buffer, two)
    assert :ok = Buffer.flush(buffer)
    assert {:reply, :ok} = reply(first)
    assert {:reply, :ok} = reply(second)
  end

  test "a full buffer refuses the next body" do
    buffer = start_buffer(max_rows: 1)

    request = push(buffer, item())
    assert {:error, :full} = Buffer.push(buffer, item())
    assert :timeout = reply(request)
    assert :ok = Buffer.flush(buffer)
    assert {:reply, :ok} = reply(request)
  end

  test "an abrupt stop loses only an unacknowledged body" do
    buffer = start_buffer([])
    first = push(buffer, item())
    assert :ok = Buffer.flush(buffer)
    assert {:reply, :ok} = reply(first)

    request = push(buffer, item())
    _ = :sys.get_state(buffer)
    pid = Process.whereis(buffer)
    Process.exit(pid, :kill)
    assert {:error, {:killed, _}} = :gen_server.wait_response(request, 1_000)
    assert {:error, :unavailable} = Buffer.push(pid, item())
    assert Repo.aggregate(Payload, :count) == 1
  end

  test "a flush that waits for the database keeps the bodies, and the next flush stores them" do
    # A database that does not answer does not use up the tries.
    buffer = start_buffer(max_tries: 1)
    request = push(buffer, item())

    # The test holds the shared connection, so the store of the buffer waits
    # in the pool queue until it gives up, as with a database that is down.
    Repo.transaction(fn -> assert {:error, :unavailable} = Buffer.flush(buffer) end)
    assert Repo.aggregate(Payload, :count) == 0
    assert :timeout = reply(request)

    assert :ok = Buffer.flush(buffer)
    assert {:reply, :ok} = reply(request)
    assert Repo.aggregate(Payload, :count) == 1
    assert Repo.aggregate(Event, :count) == length(item().rows)
  end

  test "a body that Postgres keeps refusing does not block the bodies behind it" do
    stuck =
      Ingest.prepare("logs", request_log("stuck-#{System.unique_integer([:positive])}"), %{})

    # The good body has its own request ID: other async tests hold the
    # request rows of the fixtures, and the lock timeout below would end
    # its wait too.
    good = Ingest.prepare("logs", request_log("good-#{System.unique_integer([:positive])}"), %{})

    # Another transaction holds the request row of the stuck body, so its
    # insert waits and Postgres ends the wait with lock_not_available.
    test = self()

    holder =
      spawn_link(fn ->
        owner = Sandbox.start_owner!(Repo)
        Ingest.store([stuck])
        send(test, :held)
        receive do: (:release -> Sandbox.stop_owner(owner))
        send(test, :released)
      end)

    assert_receive :held, 5_000
    Repo.query!("SET LOCAL lock_timeout = '50ms'")
    buffer = start_buffer(max_tries: 3)
    first = push(buffer, stuck)
    second = push(buffer, good)

    assert {:error, :unavailable} = Buffer.flush(buffer)
    assert Repo.aggregate(Payload, :count) == 1
    assert Repo.aggregate(Event, :count) == length(good.rows)
    assert {:reply, :ok} = reply(second)
    assert :timeout = reply(first)

    assert {:error, :unavailable} = Buffer.flush(buffer)
    assert Repo.aggregate(Payload, :count) == 1

    # The third try is the last: the stuck body keeps its payload without rows.
    assert :ok = Buffer.flush(buffer)
    assert Repo.aggregate(Payload, :count) == 2
    assert Repo.aggregate(Event, :count) == length(good.rows)

    assert {:reply, :ok} = reply(first)
    send(holder, :release)
    assert_receive :released, 5_000
  end

  test "a stop stores what the buffer holds, batch after batch" do
    buffer = start_buffer(batch_rows: 1)
    requests = for _ <- 1..4, do: push(buffer, item())
    _ = :sys.get_state(buffer)

    stop_supervised!(buffer)

    for request <- requests, do: assert({:reply, :ok} = reply(request))
    assert Repo.aggregate(Payload, :count) == 4
  end

  test "a body whose rows do not store keeps its payload, and the others keep their rows" do
    good = item()
    bad = %{good | rows: [%{hd(good.rows) | time: nil, source_key: nil}]}

    assert [] = Ingest.store([good, bad])

    assert Repo.aggregate(Payload, :count) == 2
    assert Repo.aggregate(Event, :count) == length(good.rows)
  end

  test "a body that does not store at all is dropped, once, and does not block the buffer" do
    good = item()
    # Postgres refuses a NUL character in a string.
    poison = %{good | body: put_in(good.body, ["resourceLogs"], [%{"schemaUrl" => "a\u0000b"}])}
    buffer = start_buffer([])
    first = push(buffer, good)
    second = push(buffer, poison)

    assert :ok = Buffer.flush(buffer)
    assert {:reply, :ok} = reply(first)
    assert {:reply, {:error, :unavailable}} = reply(second)
    assert :ok = Buffer.flush(buffer)

    assert Repo.aggregate(Payload, :count) == 1
    assert Repo.aggregate(Event, :count) == length(good.rows)
  end

  test "a hook in the same batch as the OpenTelemetry rows of its session takes their team" do
    otlp = item()
    session = hd(otlp.rows).session_id

    hook =
      Ingest.prepare_hook(
        %{"session_id" => session, "hook_event_name" => "Stop"},
        %{"x-geared-agent" => "claude_code"},
        %{}
      )

    # The hook comes first in the batch. The OpenTelemetry rows still store first.
    assert [] = Ingest.store([hook, otlp])

    assert [team] = hook_teams(session)
    assert team == hd(otlp.rows).attributes["team.name"]
  end

  test "a hook row with its own team keeps it" do
    otlp = item()
    session = hd(otlp.rows).session_id
    body = %{"session_id" => session, "hook_event_name" => "Stop"}
    headers = %{"x-geared-agent" => "claude_code"}

    assert [] =
             Ingest.store([
               otlp,
               Ingest.prepare_hook(body, headers, %{}),
               Ingest.prepare_hook(
                 %{body | "hook_event_name" => "SessionEnd"},
                 headers,
                 %{"team.name" => "Platform"}
               )
             ])

    assert Enum.sort(hook_teams(session)) ==
             Enum.sort(["Platform", hd(otlp.rows).attributes["team.name"]])
  end

  defp hook_teams(session) do
    Repo.all(
      from e in Event,
        where: e.source == "hook" and e.session_id == ^session,
        select: e.attributes["team.name"]
    )
  end
end
