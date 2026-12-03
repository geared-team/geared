defmodule Geared.IngestTest do
  use Geared.DataCase, async: true
  @moduletag :capture_log

  alias Ecto.Adapters.SQL.Sandbox
  alias Geared.Activity.Event
  alias Geared.Ingest
  alias Geared.Ingest.Payload

  # The error as Postgrex makes it from the SQLSTATE of the server.
  defp postgres_error(sqlstate),
    do: Postgrex.Error.exception(postgres: %{code: sqlstate, severity: "ERROR", message: "x"})

  test "a deadlock, a serialization failure, a lock wait and a cancel are transient" do
    for sqlstate <- ~w(40P01 40001 55P03 57014),
        do: assert(Ingest.transient?(postgres_error(sqlstate)), sqlstate)

    assert Ingest.transient?(%DBConnection.ConnectionError{message: "closed"})

    # A bad character or a duplicate key is a fault of the payload.
    refute Ingest.transient?(postgres_error("22021"))
    refute Ingest.transient?(postgres_error("23505"))
    refute Ingest.transient?(%ArgumentError{})
  end

  test "a payload whose rows meet a transient error keeps its rows for the next try" do
    request = "lock-#{System.unique_integer([:positive])}"
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    body = %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [attr.("session.id", request), attr.("request_id", request)]
                }
              ]
            }
          ]
        }
      ]
    }

    # Another transaction holds the request row, so the insert waits for it
    # and Postgres ends the wait with lock_not_available.
    test = self()

    holder =
      spawn_link(fn ->
        owner = Sandbox.start_owner!(Repo)
        Ingest.ingest("logs", body)
        send(test, :held)
        receive do: (:release -> Sandbox.stop_owner(owner))
        send(test, :released)
      end)

    assert_receive :held, 5_000
    Repo.query!("SET LOCAL lock_timeout = '50ms'")

    assert_raise DBConnection.ConnectionError, fn -> Ingest.ingest("logs", body) end
    assert Repo.aggregate(Payload, :count) == 0

    send(holder, :release)
    assert_receive :released, 5_000
    assert %Payload{} = Ingest.ingest("logs", body)
    assert Repo.aggregate(Event, :count) == 1
  end
end
