defmodule Geared.IngestTest do
  use Geared.DataCase, async: true, group: :shared_keys
  @moduletag :capture_log

  alias Ecto.Adapters.SQL.Sandbox
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest
  alias Geared.Ingest.Payload

  import Geared.Fixtures, only: [otlp: 1, request_log: 1]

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
    body = request_log("lock-#{System.unique_integer([:positive])}")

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

  test "a payload that arrives twice adds its rows once" do
    for {signal, fixture, schema} <- [
          {"logs", "claude_logs", Event},
          {"metrics", "claude_metrics", MetricPoint},
          {"logs", "codex_logs", Event},
          {"metrics", "codex_metrics", MetricPoint}
        ] do
      body = otlp(fixture)
      Ingest.ingest(signal, body)
      count = Repo.aggregate(schema, :count)
      assert count > 0

      Ingest.ingest(signal, body)
      assert Repo.aggregate(schema, :count) == count, fixture

      # Another writer can prepare the same records before the first transaction commits.
      rows = Ingest.prepare(signal, body, %{}).rows
      assert rows != []
      assert {0, _} = Repo.insert_all(schema, rows, on_conflict: :nothing)
    end
  end

  test "rows that differ only in an attribute that Geared drops stay apart" do
    point = fn language ->
      %{
        "attributes" => [
          %{"key" => "decision", "value" => %{"stringValue" => "accept"}},
          %{"key" => "language", "value" => %{"stringValue" => language}}
        ],
        "timeUnixNano" => "1764000000000000000",
        "asInt" => "1"
      }
    end

    body = %{
      "resourceMetrics" => [
        %{
          "resource" => %{
            "attributes" => [%{"key" => "session.id", "value" => %{"stringValue" => "s1"}}]
          },
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => "claude_code.code_edit_tool.decision",
                  "sum" => %{
                    "aggregationTemporality" => 1,
                    "dataPoints" => [point.("Elixir"), point.("Rust")]
                  }
                }
              ]
            }
          ]
        }
      ]
    }

    Ingest.ingest("metrics", body)
    Ingest.ingest("metrics", body)
    assert Repo.aggregate(MetricPoint, :count) == 2

    # The same record in another payload, with another dropped attribute.
    [rm] = body["resourceMetrics"]

    other =
      put_in(
        body["resourceMetrics"],
        [
          update_in(
            rm,
            ["scopeMetrics", Access.at(0), "metrics", Access.at(0), "sum", "dataPoints"],
            fn _ -> [point.("Go")] end
          )
        ]
      )

    Ingest.ingest("metrics", other)
    assert Repo.aggregate(MetricPoint, :count) == 3

    # Two equal records in one payload both stay.
    twice =
      put_in(
        body["resourceMetrics"],
        [
          update_in(
            rm,
            ["scopeMetrics", Access.at(0), "metrics", Access.at(0), "sum", "dataPoints"],
            fn _ -> [point.("Zig"), point.("Zig")] end
          )
        ]
      )

    Ingest.ingest("metrics", twice)
    Ingest.ingest("metrics", twice)
    assert Repo.aggregate(MetricPoint, :count) == 5
  end
end
