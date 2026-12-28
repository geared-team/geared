defmodule Geared.HistoricalImport do
  @moduledoc "Imports one original OTLP JSON export request into a Community database."

  alias Geared.{Activity, Ingest, Repo, Rollups}

  @max_bytes 4 * 1024 * 1024
  @max_records 1000

  def main(mode) do
    Application.ensure_loaded(:geared)
    {:ok, _} = Application.ensure_all_started(:ssl)
    Logger.put_process_level(self(), :none)
    input = IO.binread(:stdio, @max_bytes + 1)

    {:ok, result, _} =
      Ecto.Migrator.with_repo(Repo, fn _ ->
        Repo.checkout(fn ->
          if Geared.Operations.ready?(), do: run(input, mode), else: {:error, :database_not_ready}
        end)
      end)

    case result do
      {:ok, report} -> IO.puts(JSON.encode!(report))
      {:error, reason} -> fail(reason)
    end
  rescue
    _ -> fail(:import_failed)
  end

  defp fail(reason) do
    IO.puts(:stderr, "Import failed (#{reason}).")
    System.halt(1)
  end

  def run(input, mode) when mode in [:preview, :apply] do
    with false <- Application.fetch_env!(:geared, :cloud),
         {:ok, item} <- prepare(input) do
      {first, last} = Enum.min_max_by(item.rows, & &1.time, DateTime)

      report = %{
        signal: item.signal,
        records: length(item.rows),
        first: first.time,
        last: last.time
      }

      cond do
        DateTime.before?(first.time, Rollups.retention_limit()) -> {:error, :outside_retention}
        DateTime.after?(last.time, DateTime.utc_now()) -> {:error, :future_record}
        mode == :preview -> {:ok, report}
        true -> insert(item, report)
      end
    else
      true -> {:error, :community_only}
      error -> error
    end
  end

  defp insert(item, report) do
    Repo.transaction(fn ->
      # Live ingestion checks hashes before insert. Serialize imports because that index is not unique.
      Repo.query!("SELECT pg_advisory_xact_lock(hashtext('geared.historical_import'))")
      inserted = Activity.insert(item.schema, item.rows)
      Map.merge(report, %{inserted: inserted, skipped: report.records - inserted})
    end)
  end

  defp prepare(input) when is_binary(input) and byte_size(input) > @max_bytes,
    do: {:error, :request_too_large}

  defp prepare(input) when is_binary(input) do
    with {:ok, body} <- JSON.decode(input),
         {signal, count} when is_integer(count) <- request(body),
         %{rows: [_ | _] = rows} = item <- Ingest.prepare(signal, body, %{}),
         true <- length(rows) == count and Enum.all?(rows, &valid_row?/1) do
      {:ok, item}
    else
      _ -> {:error, :invalid_request}
    end
  rescue
    _ in [ArgumentError, FunctionClauseError, KeyError, BadMapError] -> {:error, :invalid_request}
  end

  defp prepare(_), do: {:error, :invalid_request}

  defp request(%{"resourceLogs" => resources} = body) when map_size(body) == 1 do
    {"logs", count(resources, "scopeLogs", "logRecords", &log_count/1)}
  end

  defp request(%{"resourceMetrics" => resources} = body) when map_size(body) == 1 do
    {"metrics", count(resources, "scopeMetrics", "metrics", &metric_count/1)}
  end

  defp request(_), do: :error

  # Reject empty branches and cap expansion before each row inherits the resource attributes.
  defp count(resources, scopes, records, count_record) do
    sum(resources, fn resource ->
      if byte_size(JSON.encode!(resource["resource"])) <= 16_384 and
           attributes?(Map.get(resource, "resource", %{})) do
        sum(resource[scopes], fn scope -> sum(scope[records], count_record) end)
      end
    end)
  end

  defp sum([_ | _] = list, fun) do
    Enum.reduce_while(list, 0, fn item, total ->
      case fun.(item) do
        n when is_integer(n) and total + n <= @max_records -> {:cont, total + n}
        _ -> {:halt, :invalid}
      end
    end)
  end

  defp sum(_, _), do: :invalid

  defp log_count(record) do
    if attributes?(record) and
         (not Map.has_key?(record, "body") or valid_value?(record["body"])) and
         (record["body"] != nil or is_binary(record["eventName"]) or
            record["attributes"] not in [nil, []]),
       do: 1
  end

  defp metric_count(metric) do
    case metric
         |> Map.take(~w(sum histogram gauge exponentialHistogram summary))
         |> Map.to_list() do
      [{kind, %{"aggregationTemporality" => 1, "dataPoints" => points}}]
      when kind in ["sum", "histogram"] ->
        sum(points, fn point ->
          if attributes?(point) and valid_point?(kind, point), do: 1
        end)

      _ ->
        :invalid
    end
  end

  defp valid_point?("sum", point) do
    case Map.take(point, ~w(asInt asDouble)) |> Map.to_list() do
      [{"asInt", n}] -> integer?(n)
      [{"asDouble", n}] -> is_number(n)
      _ -> false
    end
  end

  defp valid_point?("histogram", point) do
    is_number(point["sum"]) and integer?(point["count"]) and
      Ingest.Otlp.number(point["count"]) >= 0 and
      not Map.has_key?(point, "asInt") and not Map.has_key?(point, "asDouble")
  end

  defp attributes?(record) do
    attrs = Map.get(record, "attributes", [])

    is_list(attrs) and
      Enum.all?(attrs, fn
        %{"key" => key, "value" => value} -> is_binary(key) and key != "" and valid_value?(value)
        _ -> false
      end)
  end

  defp valid_value?(value) when is_map(value) and map_size(value) == 1 do
    case value do
      %{"stringValue" => v} ->
        is_binary(v)

      %{"intValue" => v} ->
        integer?(v)

      %{"doubleValue" => v} ->
        is_number(v)

      %{"boolValue" => v} ->
        is_boolean(v)

      %{"arrayValue" => %{"values" => items}} when is_list(items) ->
        Enum.all?(items, &valid_value?/1)

      _ ->
        false
    end
  end

  defp valid_value?(_), do: false

  defp integer?(n) when is_binary(n) and byte_size(n) <= 20, do: match?({_, ""}, Integer.parse(n))
  defp integer?(n), do: is_integer(n)

  defp valid_row?(row) do
    is_struct(row.time, DateTime) and is_binary(row.name) and String.trim(row.name) != "" and
      (is_nil(row.session_id) or is_binary(row.session_id)) and
      (is_nil(row[:start_time]) or not DateTime.after?(row.start_time, row.time))
  end
end
