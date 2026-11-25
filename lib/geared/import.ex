defmodule Geared.Import do
  @moduledoc """
  Imports local Claude Code and Codex transcripts, so a new user sees history
  from before telemetry was on.

  Rules:

  - Every imported row has a deterministic `source_key`. A second import of
    the same files inserts nothing new.
  - A session that has OpenTelemetry data is not imported. OpenTelemetry has
    the reported cost and the agent's own active time, so it wins.
  - Files that did not change since the last import are not read again.
  - Only records from the last `days` days are kept. A file can be recent and
    still hold older records, for example from a long session.
  """

  import Ecto.Query
  alias Geared.{Activity, Repo}
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Import.{Claude, Codex}

  # Increase this number when the parsers extract something new, so the next
  # import reads files again that did not change.
  @parser_version 3

  # Rows that OpenTelemetry never sends. The import keeps them also for a
  # session that has OpenTelemetry data.
  @import_only_kinds ["pull_request"]

  def run(opts \\ []) do
    dirs =
      Application.get_env(:geared, :import_dirs,
        claude: "~/.claude/projects",
        codex: "~/.codex/sessions"
      )

    opts =
      Keyword.merge(
        [days: 30, team: nil, claude_dir: dirs[:claude], codex_dir: dirs[:codex]],
        opts
      )

    started = System.monotonic_time(:millisecond)
    since = System.os_time(:second) - opts[:days] * 86_400

    files =
      [{Claude, opts[:claude_dir]}, {Codex, opts[:codex_dir]}]
      |> Enum.flat_map(fn {parser, dir} -> list(parser, Path.expand(dir), since) end)
      # Oldest first, and in this order below: when a resumed session copies
      # records into a newer file, the original session keeps them.
      |> Enum.sort_by(& &1.mtime)

    known = known_files(Enum.map(files, & &1.path))
    changed = Enum.reject(files, &(known[&1.path] == {&1.size, &1.mtime, @parser_version}))

    parsed =
      changed
      |> Task.async_stream(&{&1, parse(&1)}, timeout: :infinity)
      |> Enum.map(fn {:ok, result} -> result end)

    rows =
      parsed
      |> Enum.flat_map(fn {_file, result} ->
        if match?({:ok, _}, result), do: elem(result, 1), else: []
      end)
      |> Enum.reject(&(is_nil(&1.session_id) or DateTime.to_unix(&1.time) < since))

    otel = otel_sessions(rows |> Enum.map(& &1.session_id) |> Enum.uniq())

    {skipped, rows} =
      Enum.split_with(
        rows,
        &(MapSet.member?(otel, &1.session_id) and &1[:kind] not in @import_only_kinds)
      )

    rows = Enum.map(rows, &put_team(&1, opts[:team]))

    {events, points} = Enum.split_with(rows, & &1.event)
    inserted_events = Activity.insert(Event, Enum.map(events, &event_row/1))
    inserted_points = Activity.insert(MetricPoint, Enum.map(points, &point_row/1))
    # A file that failed is not remembered, so the next import reads it again.
    remember_files(for {file, {:ok, _}} <- parsed, do: file)

    Activity.broadcast("import")

    %{
      files: length(files),
      files_read: length(changed),
      sessions: rows |> Enum.map(& &1.session_id) |> Enum.uniq() |> length(),
      sessions_with_otel: skipped |> Enum.map(& &1.session_id) |> Enum.uniq() |> length(),
      rows_inserted: inserted_events + inserted_points,
      milliseconds: System.monotonic_time(:millisecond) - started
    }
  end

  defp list(parser, dir, since) do
    Path.join(dir, "**/*.jsonl")
    |> Path.wildcard()
    |> Enum.flat_map(fn path ->
      case File.stat(path, time: :posix) do
        {:ok, %{mtime: mtime, size: size}} when mtime >= since ->
          [%{parser: parser, path: path, size: size, mtime: mtime}]

        _ ->
          []
      end
    end)
  end

  # One unreadable file must not stop the import of the others.
  defp parse(%{parser: parser, path: path}) do
    {:ok, parser.parse(path)}
  rescue
    e -> {:error, e}
  end

  defp known_files(paths) do
    from(f in "imported_files",
      where: f.path in ^paths,
      select: {f.path, {f.size, f.mtime, f.parser_version}}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp remember_files(files) do
    now = DateTime.utc_now()

    entries =
      Enum.map(
        files,
        &%{
          path: &1.path,
          size: &1.size,
          mtime: &1.mtime,
          parser_version: @parser_version,
          inserted_at: now,
          updated_at: now
        }
      )

    entries
    |> Enum.chunk_every(1000)
    |> Enum.each(
      &Repo.insert_all("imported_files", &1,
        on_conflict: {:replace, [:size, :mtime, :parser_version, :updated_at]},
        conflict_target: :path
      )
    )
  end

  defp otel_sessions([]), do: MapSet.new()

  defp otel_sessions(ids) do
    events =
      from(e in Event,
        where: e.source == "otel" and e.session_id in ^ids,
        distinct: true,
        select: e.session_id
      )

    points =
      from(p in MetricPoint,
        where: p.source == "otel" and p.session_id in ^ids,
        distinct: true,
        select: p.session_id
      )

    (Repo.all(events) ++ Repo.all(points)) |> MapSet.new()
  end

  defp put_team(row, nil), do: row
  defp put_team(row, team), do: %{row | attributes: Map.put(row.attributes, "team.name", team)}

  defp event_row(r) do
    r
    |> Map.take([:source_key, :agent, :name, :kind, :session_id, :time, :data, :attributes])
    |> Map.put(:source, "import")
  end

  defp point_row(r) do
    r
    |> Map.take([:source_key, :agent, :name, :measure, :session_id, :time, :value, :attributes])
    |> Map.merge(%{source: "import", temporality: 1, instrument: "sum"})
  end

  @doc "Whether a shell command creates a pull request."
  def pr_create?(cmd), do: is_binary(cmd) and cmd =~ ~r/\bgh\s+pr\s+create\b/

  @pr_url ~r{https://github\.com/([\w.-]+)/([\w.-]+)/pull/(\d+)}

  @doc """
  The pull request links in the output of a `gh pr create` call. Geared
  keeps only the URL, the repository and the number from that output.
  """
  def pr_links(text) do
    @pr_url
    |> Regex.scan(text)
    |> Enum.map(fn [url, owner, name, number] ->
      %{"url" => url, "repo" => "#{owner}/#{name}", "number" => String.to_integer(number)}
    end)
    |> Enum.uniq()
  end

  @doc false
  def time(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)

    DateTime.truncate(dt, :microsecond)
    |> then(&%{&1 | microsecond: {elem(&1.microsecond, 0), 6}})
  end
end
