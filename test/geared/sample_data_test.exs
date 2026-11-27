defmodule Geared.SampleDataTest do
  # The load locks the data tables, so this module does not run with others.
  use Geared.DataCase, async: false

  @moduletag :pull_requests

  # Each test loads the full demo data, about 16 s on an idle machine.
  @moduletag timeout: 180_000

  import ExUnit.CaptureIO
  alias Geared.{Annotations, Fixtures, Ingest, SampleData, Seats}

  @real_session "00000000-0000-4000-8000-000000000001"

  defp load, do: capture_io(fn -> send(self(), {:result, SampleData.load()}) end)

  defp counts do
    tables =
      Repo.query!("SELECT tablename FROM pg_tables WHERE schemaname = current_schema()").rows

    Map.new(List.flatten(tables), fn table ->
      {table, Repo.aggregate(from(t in table), :count)}
    end)
  end

  test "removing the sample data puts every table back to its row count before the load" do
    before = counts()

    load()
    assert_received {:result, :ok}
    assert SampleData.loaded?()
    assert Repo.aggregate(from(e in "events"), :count) > 1000

    assert SampleData.remove() == :ok
    refute SampleData.loaded?()
    assert counts() == before
  end

  test "the load needs empty data tables" do
    Ingest.ingest("logs", Fixtures.otlp("claude_logs"))

    load()
    assert_received {:result, {:error, :not_empty}}
    refute SampleData.loaded?()
  end

  test "removing the sample data keeps the rows that arrived after the load" do
    load()
    assert_received {:result, :ok}

    # A real session on a team with the name of a sample team, a changed
    # seat, a real change on the timeline and a real pull request.
    Ingest.ingest("logs", Fixtures.otlp("claude_logs"), "platform")
    {:ok, _} = Seats.save(%{"claude_code" => "3", "codex" => "22", "cursor" => "4"})

    {:ok, annotation} =
      Annotations.create(Geared.Accounts.Scope.open(), %{
        local_at: ~N[2026-11-01 09:00:00],
        title: "Real change",
        team: "platform"
      })

    pr =
      Fixtures.pull_request!(%{
        url: "https://github.com/real/repo/pull/1",
        repo: "real/repo",
        number: 1,
        title: "Real",
        state: "open",
        author: "ana",
        opened_at: ~U[2026-11-01 09:00:00Z],
        synced_at: ~U[2026-11-01 09:00:00Z]
      })

    real_events =
      Repo.all(from(e in "events", where: e.session_id == @real_session, select: e.id))

    assert real_events != []

    assert SampleData.remove() == :ok

    assert Repo.all(from(e in "events", select: e.id)) |> Enum.sort() == Enum.sort(real_events)

    assert Repo.all(from(f in "session_facts", select: f.session_id)) |> Enum.uniq() == [
             @real_session
           ]

    assert Seats.counts() == %{"claude_code" => 3}
    assert Repo.all(from(a in "annotations", select: a.id)) == [annotation.id]
    assert Repo.all(from(p in "pull_requests", select: p.id)) == [pr.id]
  end
end
