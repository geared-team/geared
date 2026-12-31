defmodule Geared.OperationsStorageTest do
  use Geared.DataCase, async: false
  alias Geared.Operations.{History, Storage}

  if Application.compile_env(:geared, :cloud) do
    test "retention omits instance storage measurements in Cloud" do
      History.track("retention", fn -> :keep_all end)
      assert [nil] == Repo.all(from r in "maintenance_runs", select: r.table_bytes)
    end
  else
    test "daily samples use the active schema and require one full day for a projection" do
      now = DateTime.utc_now()
      report = Storage.report()
      assert is_nil(report.growth)
      {"Events", event_bytes} = List.keyfind(report.groups, "Events", 0)
      assert report.total_bytes == Enum.sum_by(report.groups, &elem(&1, 1))
      assert event_bytes > 0

      for _ <- 1..2 do
        assert :keep_all = History.track("retention", fn -> Geared.Retention.run(now) end)
      end

      assert [bytes, nil] =
               Repo.all(from r in "maintenance_runs", order_by: r.id, select: r.table_bytes)

      assert is_integer(bytes) and bytes > event_bytes
      assert is_nil(Storage.report().growth)

      sample(DateTime.add(now, -31, :day), 0)
      prior = div(bytes, 2)
      baseline = DateTime.add(now, -2, :day)
      sample(baseline, prior)
      before = DateTime.diff(DateTime.utc_now(), baseline)
      report = Storage.report()
      after_report = DateTime.diff(DateTime.utc_now(), baseline)

      assert report.growth.since == baseline
      change = report.total_bytes - prior
      assert change > 0

      assert Enum.any?(before..after_report, fn seconds ->
               daily = change * 86_400 / seconds

               report.growth.daily_bytes == round(daily) and
                 report.growth.projected_bytes == round(report.total_bytes + 30 * daily)
             end)

      import Phoenix.LiveViewTest
      html = render_component(&GearedWeb.InstanceStorage.storage/1, report: report)

      assert LazyHTML.from_fragment(html) |> LazyHTML.query("#storage-growth") |> LazyHTML.text() =~
               "30 days"
    end
  end

  test "a decrease in table size does not predict further shrinkage" do
    sample(DateTime.add(DateTime.utc_now(), -4, :day), Storage.report().total_bytes + 1_000_000)
    growth = Storage.report().growth
    assert growth.daily_bytes < 0
    assert is_nil(growth.projected_bytes)
  end

  test "the preview respects age, retained links and an unset limit" do
    now = DateTime.utc_now()

    for {kind, days} <- [{nil, 40}, {"commit", 50}, {"pull_request", 50}, {"prompt", 1}] do
      Repo.insert!(%Geared.Activity.Event{
        kind: kind,
        name: "test",
        attributes: %{},
        time: DateTime.add(now, -days, :day)
      })
    end

    report = Storage.report()
    {"Events", bytes} = List.keyfind(report.groups, "Events", 0)
    assert report.retention == %{days: nil, bytes: div(bytes, 4)}
    assert {:ok, _} = Geared.Retention.save_setting(%{"raw_days" => "45"})
    assert Storage.report().retention == %{days: 45, bytes: 0}
  end

  defp sample(time, bytes) do
    Repo.insert_all("maintenance_runs", [
      %{job: "retention", outcome: "ok", duration_ms: 1, finished_at: time, table_bytes: bytes}
    ])
  end
end
