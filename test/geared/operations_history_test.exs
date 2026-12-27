defmodule Geared.OperationsHistoryTest do
  use Geared.DataCase, async: true
  alias Geared.Operations.History

  test "the log preserves results and exceptions without their contents" do
    assert %{failed: 2} = History.track("notifications", fn -> %{failed: 2} end)
    assert :keep_all = History.track("retention", fn -> :keep_all end)

    assert_raise RuntimeError, "private", fn ->
      History.track("github", fn -> raise "private" end)
    end

    assert [%{job: "github", outcome: "failed"}, %{outcome: "skipped"}, %{outcome: "failed"}] =
             History.recent(3)

    refute inspect(History.recent(3)) =~ "private"
    assert {"github", "failed"} in History.latest()
  end

  test "a forecast needs a comparable day of positive growth" do
    disk = %{total_bytes: 1000, free_bytes: 400}
    assert History.days_left(disk) == nil

    Repo.insert_all("maintenance_runs", [
      %{
        job: "retention",
        outcome: "ok",
        duration_ms: 10,
        finished_at: DateTime.add(DateTime.utc_now(), -2, :day),
        total_bytes: 1000,
        free_bytes: 600
      }
    ])

    assert History.days_left(disk) == 4
    assert History.days_left(%{disk | total_bytes: 2000}) == nil
    assert History.days_left(%{disk | free_bytes: 800}) == nil
  end
end
