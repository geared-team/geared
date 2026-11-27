defmodule GearedWeb.DateRangeTest do
  # The tests change the dashboard time zone.
  use Geared.DataCase, async: false

  alias GearedWeb.DateRange

  @presets [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"90d", "90 days", 90}]
  @with_all [{"7d", "7 days", 7}, {"all", "All time", nil}]
  # 14:00 in Sao Paulo (UTC-3).
  @now ~U[2026-11-27 17:00:00Z]

  setup do
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")
    on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)
  end

  defp parse(params, presets \\ @presets), do: DateRange.parse(params, presets, "30d", now: @now)
  defp window(range), do: Map.take(DateRange.filters(range, %{}, @now), [:since, :until])

  test "a preset is the last days up to now, and an unknown preset is the default" do
    assert %{key: "7d"} = range = parse(%{"range" => "7d"})
    assert window(range) == %{since: ~U[2026-11-20 17:00:00Z], until: @now}
    assert DateRange.live?(range)
    assert %{key: "30d"} = parse(%{"range" => "1y"})
  end

  test "a custom range is whole local days, from local midnight to the next one" do
    range = parse(%{"from" => "2026-11-02", "to" => "2026-11-08"})

    assert range.key == "custom"

    assert window(range) == %{
             since: ~U[2026-11-02 03:00:00.000000Z],
             until: ~U[2026-11-09 03:00:00.000000Z]
           }

    refute DateRange.live?(range)
    assert DateRange.days(range, @now) == 7.0
    assert DateRange.query(range) == %{from: "2026-11-02", to: "2026-11-08"}
    assert DateRange.label(range) == "Nov 2 – Nov 8"
  end

  test "a custom range up to today ends now, and a future day becomes today" do
    range = parse(%{"from" => "2026-11-30", "to" => "2026-11-20"})

    assert {range.from, range.to} == {~D[2026-11-20], ~D[2026-11-27]}
    assert window(range) == %{since: ~U[2026-11-20 03:00:00.000000Z], until: @now}
    assert DateRange.live?(range)
  end

  test "a custom range keeps its last 180 days, except on a page with all time" do
    params = %{"from" => "2025-11-01", "to" => "2026-11-01"}

    assert parse(params).from == ~D[2026-05-06]
    assert parse(params, @with_all).from == ~D[2025-11-01]
    assert parse(params, @with_all) |> DateRange.label() == "Nov 1, 2025 – Nov 1, 2026"
  end

  test "an invalid date falls back to the preset" do
    assert %{key: "7d"} = parse(%{"from" => "2026-11-31", "to" => "2026-12-01", "range" => "7d"})
  end
end
