defmodule GearedWeb.DateRangeTest do
  # The tests change the dashboard time zone.
  use Geared.DataCase, async: false

  alias GearedWeb.DateRange

  # 14:00 in Sao Paulo (UTC-3).
  @now ~U[2026-11-27 17:00:00Z]

  setup do
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")
    on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)
  end

  defp parse(params), do: DateRange.parse(params, "30d", @now)

  defp window(range, opts \\ []),
    do: Map.take(DateRange.filters(range, %{}, [now: @now] ++ opts), [:since, :until])

  test "a preset is the last days up to now, and an unknown preset is the default" do
    assert %{key: "7d"} = range = parse(%{"range" => "7d"})
    assert window(range) == %{since: ~U[2026-11-20 17:00:00Z], until: @now}
    assert DateRange.live?(range)
    assert DateRange.trailing(range, "7 days") == "last 7 days"
    assert %{key: "30d"} = parse(%{"range" => "1y"})
  end

  test "all time starts at the first data, or at the start of the page" do
    range = parse(%{"range" => "all"})
    assert window(range) == %{since: DateTime.add(@now, -30 * 86_400), until: @now}

    assert window(range, all_since: ~U[1970-01-01 00:00:00Z]) ==
             %{since: ~U[1970-01-01 00:00:00Z], until: @now}
  end

  test "a custom range is whole local days, from local midnight to the next one" do
    range = parse(%{"from" => "2026-11-02", "to" => "2026-11-08"})

    assert range.key == "custom"

    assert window(range) == %{
             since: ~U[2026-11-02 03:00:00.000000Z],
             until: ~U[2026-11-09 03:00:00.000000Z]
           }

    refute DateRange.live?(range)
    assert DateRange.days(range, now: @now) == 7.0
    assert DateRange.query(range) == %{from: "2026-11-02", to: "2026-11-08"}
    assert DateRange.label(range) == "Nov 2 – Nov 8"
    assert DateRange.trailing_title(range, "7 days") == "7 days to Nov 8"
  end

  test "a custom range up to today ends now, and a future day becomes today" do
    range = parse(%{"from" => "2026-11-30", "to" => "2026-11-20"})

    assert {range.from, range.to} == {~D[2026-11-20], ~D[2026-11-27]}
    assert window(range) == %{since: ~U[2026-11-20 03:00:00.000000Z], until: @now}
    assert DateRange.live?(range)
  end

  test "a range over two years names the years" do
    range = parse(%{"from" => "2025-11-01", "to" => "2026-11-01"})
    assert DateRange.label(range) == "Nov 1, 2025 – Nov 1, 2026"
  end

  test "an invalid date falls back to the preset" do
    assert %{key: "7d"} = parse(%{"from" => "2026-11-31", "to" => "2026-12-01", "range" => "7d"})
  end

  test "a preset link keeps the other parameters of the page" do
    range = %{
      parse(%{})
      | path: "/usage",
        query: %{"team" => "web", "from" => "2026-11-01", "to" => "2026-11-02"}
    }

    assert DateRange.preset_path(range, "7d") == "/usage?range=7d&team=web"
  end
end
