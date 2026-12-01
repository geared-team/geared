defmodule Geared.RemoveSampleDataMigrationTest do
  use Geared.DataCase, async: true

  alias Geared.{Annotations, Ingest}

  Code.require_file("priv/repo/migrations/20261130233423_remove_sample_data.exs")
  alias Geared.Repo.Migrations.RemoveSampleData

  defp session(id) do
    Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, %{
      "x-geared-agent" => "claude_code"
    })
  end

  defp annotation(title) do
    {:ok, a} =
      Annotations.create(Geared.Accounts.Scope.open(), %{
        local_at: ~N[2026-11-01 09:00:00],
        title: title
      })

    a.id
  end

  test "deletes the rows that the sample data table marks, and keeps the other rows" do
    # The test database has no sample_data table any more. This transaction
    # makes it again, as an instance that loaded the sample data has it.
    Repo.query!("""
    CREATE TABLE sample_data (id bigserial PRIMARY KEY, session_ids text[] NOT NULL,
      row_ids jsonb NOT NULL, seats jsonb NOT NULL, inserted_at timestamp(0) NOT NULL)
    """)

    session("sample-1")
    session("real-1")
    sample_note = annotation("Sample change")
    real_note = annotation("Real change")
    # The admin changed the claude_code seats after the load. Codex keeps the count of the load.
    now = DateTime.utc_now(:second)

    Repo.insert_all("seats", [
      %{agent: "claude_code", count: 3, inserted_at: now, updated_at: now},
      %{agent: "codex", count: 22, inserted_at: now, updated_at: now}
    ])

    Repo.insert_all("sample_data", [
      %{
        session_ids: ["sample-1"],
        row_ids: %{"annotations" => [sample_note], "unknown_table" => [1]},
        seats: %{"claude_code" => 12, "codex" => 22},
        inserted_at: ~N[2026-11-01 09:00:00]
      }
    ])

    assert RemoveSampleData.delete_sample_rows(Repo) > 0

    sessions = fn table ->
      Repo.all(from(t in table, distinct: true, select: t.session_id)) |> Enum.sort()
    end

    assert sessions.("events") == ["real-1"]
    assert sessions.("session_facts") == ["real-1"]
    assert Repo.all(from(a in "annotations", select: a.id)) == [real_note]
    assert Repo.all(from(s in "seats", select: {s.agent, s.count})) == [{"claude_code", 3}]
  end

  test "deletes nothing without the sample data table" do
    session("real-1")

    assert RemoveSampleData.delete_sample_rows(Repo) == 0
    assert Repo.aggregate(from(e in "events"), :count) > 0
  end
end
