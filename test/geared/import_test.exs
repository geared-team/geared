defmodule Geared.ImportTest do
  use Geared.DataCase, async: true

  alias Geared.{Dashboard, Import, Telemetry}
  alias Geared.Import.{Claude, Codex}
  alias Geared.Telemetry.{Event, MetricPoint}

  @dir "test/support/fixtures/transcripts"
  @claude_session "11111111-1111-4111-8111-111111111111"
  @opts [claude_dir: "#{@dir}/claude", codex_dir: "#{@dir}/codex", days: 100_000]
  @all %{since: ~U[1970-01-01 00:00:00Z], until: ~U[2100-01-01 00:00:00Z], team: nil, agent: nil}

  defp claude_rows do
    Path.wildcard("#{@dir}/claude/**/*.jsonl") |> Enum.flat_map(&Claude.parse/1)
  end

  defp kind(rows, kind), do: Enum.filter(rows, &(&1[:kind] == kind))

  defp measure(rows, m),
    do: rows |> Enum.filter(&(&1[:measure] == m)) |> Enum.map(& &1.value) |> Enum.sum()

  defp sum(rows, key), do: rows |> Enum.map(& &1.data[key]) |> Enum.sum()

  test "Claude Code: keeps the final record of a streamed request and counts subagents for the parent session" do
    rows = claude_rows()
    requests = kind(rows, "request")

    assert length(requests) == 3
    assert Enum.all?(rows, &(&1.session_id == @claude_session))
    assert sum(requests, "output_tokens") == 50 + 20 + 30
    assert sum(requests, "cache_creation_tokens") == 600
    assert Enum.all?(requests, & &1.data["cost_estimated"])
    assert_in_delta sum(requests, "cost_usd"), 0.000203, 1.0e-9
  end

  test "Claude Code: counts tools, commits and changed lines, and only human prompts" do
    rows = claude_rows()

    # The typed prompt and the pasted one count. The /clear command, the
    # subagent task and the task notification do not.
    assert [21, 41] =
             rows |> kind("prompt") |> Enum.map(& &1.data["prompt_length"]) |> Enum.sort()

    assert [%{data: %{"tool" => "Bash", "command" => "git commit"}}, %{data: %{"tool" => "Edit"}}] =
             rows |> kind("tool_result") |> Enum.sort_by(& &1.data["tool"])

    assert measure(rows, "commits") == 1
    assert measure(rows, "lines_added") == 2
    assert measure(rows, "lines_removed") == 1
    assert hd(rows).attributes["project"] == "shop"
  end

  test "Codex: subtracts cached tokens, skips repeated token counts and keeps no tool output" do
    rows = "#{@dir}/codex/**/*.jsonl" |> Path.wildcard() |> Enum.flat_map(&Codex.parse/1)
    requests = kind(rows, "request")

    assert length(requests) == 2
    assert sum(requests, "input_tokens") == 800
    assert sum(requests, "cache_read_tokens") == 2100
    assert sum(requests, "output_tokens") == 100
    assert Enum.all?(requests, &(&1.data["model"] == "gpt-5.6-terra"))

    assert [%{data: %{"prompt_length" => 20}}] = kind(rows, "prompt")

    assert [%{data: %{"success" => false, "command" => "mix test"} = tool}] =
             kind(rows, "tool_result")

    refute inspect(tool) =~ "secret"
    assert_in_delta measure(rows, "agent_seconds"), 12.3, 0.001
  end

  test "a second import inserts nothing new" do
    first = Import.run(@opts)
    assert first.rows_inserted > 0
    totals = Dashboard.summary(@all)

    Repo.delete_all("imported_files")
    second = Import.run(@opts)

    assert second.files_read == first.files_read
    assert second.rows_inserted == 0
    assert Dashboard.summary(@all) == totals
  end

  test "does not import a session that already has OpenTelemetry data" do
    attribute = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    record = %{
      "timeUnixNano" => "1795690800000000000",
      "body" => %{"stringValue" => "claude_code.user_prompt"},
      "attributes" => [
        attribute.("session.id", @claude_session),
        attribute.("prompt_length", "5")
      ]
    }

    Telemetry.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => [record]}]}]
    })

    result = Import.run(@opts)

    assert result.sessions_with_otel == 1
    assert result.sessions == 1

    refute Repo.exists?(
             from e in Event, where: e.source == "import" and e.session_id == @claude_session
           )

    refute Repo.exists?(
             from p in MetricPoint,
               where: p.source == "import" and p.session_id == @claude_session
           )
  end

  defp tmp_dir(name) do
    dir = Path.join(System.tmp_dir!(), "geared-#{name}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  defp write_jsonl(dir, file, records) do
    File.write!(Path.join(dir, file), Enum.map_join(records, "\n", &Jason.encode!/1) <> "\n")
  end

  test "skips a record with an unexpected shape and keeps the rest of the file" do
    dir = tmp_dir("claude")
    base = %{"type" => "assistant", "sessionId" => "s-bad", "requestId" => "r1"}

    write_jsonl(dir, "s-bad.jsonl", [
      Map.merge(base, %{
        "timestamp" => "2026-11-20T10:00:00Z",
        "message" => %{
          "id" => "m1",
          "model" => "claude-haiku-5-5",
          "usage" => %{"output_tokens" => 7},
          "content" => [
            %{
              "type" => "tool_use",
              "id" => "t1",
              "name" => "MultiEdit",
              "input" => %{"edits" => [%{"old_string" => "a"}]}
            }
          ]
        }
      }),
      Map.merge(base, %{
        "timestamp" => "not a time",
        "requestId" => "r2",
        "message" => %{
          "id" => "m2",
          "model" => "claude-haiku-5-5",
          "usage" => %{"output_tokens" => 1}
        }
      })
    ])

    result = Import.run(claude_dir: dir, codex_dir: tmp_dir("none"), days: 100_000)

    assert result.files_read == 1

    assert [%{data: %{"output_tokens" => 7}}] =
             Repo.all(from e in Event, where: e.kind == "request")
  end

  test "Codex: keeps every turn when the rollout has no turn IDs" do
    dir = tmp_dir("codex")

    event = fn type, ts, ord ->
      %{
        "type" => "event_msg",
        "timestamp" => ts,
        "ordinal" => ord,
        "payload" => %{"type" => type}
      }
    end

    write_jsonl(dir, "rollout.jsonl", [
      %{
        "type" => "session_meta",
        "timestamp" => "2026-11-20T11:00:00Z",
        "payload" => %{"id" => "x-old"}
      },
      event.("task_started", "2026-11-20T11:00:00Z", 1),
      event.("task_complete", "2026-11-20T11:00:05Z", 2),
      event.("task_started", "2026-11-20T11:01:00Z", 3),
      event.("task_complete", "2026-11-20T11:01:03Z", 4)
    ])

    assert rows = Codex.parse(Path.join(dir, "rollout.jsonl"))
    assert measure(rows, "agent_seconds") == 8.0
    assert rows |> Enum.map(& &1.source_key) |> Enum.uniq() |> length() == 2
  end

  test "keeps only records inside the import window" do
    dir = tmp_dir("window")

    base = %{
      "type" => "assistant",
      "sessionId" => "s-window",
      "message" => %{"model" => "claude-haiku-5-5", "usage" => %{"output_tokens" => 1}}
    }

    old = DateTime.utc_now() |> DateTime.add(-40 * 86_400) |> DateTime.to_iso8601()
    new = DateTime.utc_now() |> DateTime.add(-1 * 86_400) |> DateTime.to_iso8601()

    write_jsonl(dir, "s-window.jsonl", [
      Map.merge(base, %{"timestamp" => old, "requestId" => "old"}),
      Map.merge(base, %{"timestamp" => new, "requestId" => "new"})
    ])

    Import.run(claude_dir: dir, codex_dir: tmp_dir("none"), days: 30)

    assert [%{data: %{"request_id" => "new"}}] =
             Repo.all(from e in Event, where: e.kind == "request")
  end

  test "sets the team on imported rows" do
    Import.run(Keyword.put(@opts, :team, "platform"))

    assert Dashboard.teams() == ["platform"]
  end
end
