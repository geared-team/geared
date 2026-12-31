defmodule Geared.HistoricalImportTest do
  use Geared.DataCase, async: false

  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.HistoricalImport
  import Geared.Fixtures, only: [otlp: 1]

  if Application.compile_env(:geared, :cloud) do
    test "Cloud rejects both preview and import before writing any records" do
      for fixture <- ["claude_logs", "codex_metrics"], mode <- [:preview, :apply] do
        assert {:error, :community_only} = HistoricalImport.run(JSON.encode!(otlp(fixture)), mode)
      end

      refute Repo.exists?(Event)
      refute Repo.exists?(MetricPoint)
    end
  else
    alias Geared.Activity.SessionFacts
    alias Geared.{Ingest, Retention}

    test "a preview does not write, and replay adds no rows or work" do
      json = JSON.encode!(otlp("claude_logs"))
      assert {:ok, %{records: 12, first: first}} = HistoricalImport.run(json, :preview)
      refute Repo.exists?(Event)
      assert {:ok, %{inserted: 12, skipped: 0}} = HistoricalImport.run(json, :apply)
      assert Repo.aggregate(Event, :min, :time) == first
      assert Repo.exists?(SessionFacts)
      queued = Repo.aggregate("rollup_queue", :count)
      assert queued > 0
      assert {:ok, %{inserted: 0, skipped: 12}} = HistoricalImport.run(json, :apply)
      assert Repo.aggregate("rollup_queue", :count) == queued
      assert Repo.aggregate(Event, :count) == 12
      refute Repo.exists?(Ingest.Payload)

      for event <- Repo.all(Event) do
        assert event.source == "otel"
        refute Map.has_key?(event.attributes, "host.arch")
      end
    end

    test "observed timestamps work, but malformed and oversized log batches fail as a unit" do
      body = otlp("codex_logs")
      assert {:ok, %{records: 30}} = HistoricalImport.run(JSON.encode!(body), :preview)
      path = ["resourceLogs", Access.at(0), "scopeLogs", Access.at(0), "logRecords"]
      [record | _] = get_in(body, path)

      for records <- [
            [record, %{}],
            [record, Map.put(record, "attributes", ["invalid"])],
            List.duplicate(record, 1001)
          ] do
        assert {:error, :invalid_request} =
                 HistoricalImport.run(JSON.encode!(put_in(body, path, records)), :apply)
      end

      refute Repo.exists?(Event)
    end

    test "original delta metrics overlap live ingestion and keep histogram values" do
      metrics = otlp("codex_metrics")
      assert {:ok, %{inserted: 12}} = HistoricalImport.run(JSON.encode!(metrics), :apply)

      assert Repo.exists?(
               from p in MetricPoint,
                 where: p.instrument == "histogram" and p.count == 1.0 and p.value == 87.0
             )

      Ingest.ingest("metrics", metrics)
      assert Repo.aggregate(MetricPoint, :count) == 12
      sums = otlp("claude_metrics")
      Ingest.ingest("metrics", sums)
      assert {:ok, %{inserted: 0, skipped: 8}} = HistoricalImport.run(JSON.encode!(sums), :apply)
      assert Repo.aggregate(MetricPoint, :count) == 20
    end

    test "rejects an entire invalid or unsupported export" do
      metrics = otlp("claude_metrics")

      path = [
        "resourceMetrics",
        Access.at(0),
        "scopeMetrics",
        Access.at(0),
        "metrics",
        Access.at(-1),
        "sum"
      ]

      for invalid <- [
            %{},
            Map.merge(metrics, otlp("claude_logs")),
            put_in(metrics, path ++ ["aggregationTemporality"], 2),
            put_in(metrics, path ++ ["dataPoints", Access.at(0), "asDouble"], "1invalid"),
            put_in(metrics, path ++ ["dataPoints", Access.at(0), "timeUnixNano"], nil),
            put_in(metrics, path ++ ["dataPoints"], [])
          ] do
        assert {:error, :invalid_request} = HistoricalImport.run(JSON.encode!(invalid), :apply)
      end

      assert {:error, :invalid_request} = HistoricalImport.run("{", :apply)

      assert {:error, :request_too_large} =
               HistoricalImport.run(String.duplicate(" ", 4_194_305), :apply)

      refute Repo.exists?(MetricPoint)
    end

    test "does not restore expired raw records or insert future records" do
      {:ok, _} = Retention.save_setting(%{raw_days: 32})

      path = [
        "resourceLogs",
        Access.at(0),
        "scopeLogs",
        Access.at(0),
        "logRecords",
        Access.at(0),
        "timeUnixNano"
      ]

      for {days, reason} <- [{-34, :outside_retention}, {1, :future_record}] do
        time = DateTime.utc_now() |> DateTime.add(days, :day) |> DateTime.to_unix(:nanosecond)
        body = put_in(Geared.Fixtures.request_log("time-boundary"), path, Integer.to_string(time))
        assert {:error, ^reason} = HistoricalImport.run(JSON.encode!(body), :apply)
      end

      refute Repo.exists?(Event)
    end
  end
end
