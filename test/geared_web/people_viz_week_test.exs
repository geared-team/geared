defmodule GearedWeb.PeopleVizWeekTest do
  use ExUnit.Case, async: true

  alias GearedWeb.PeopleViz

  # Two weeks from Monday Nov 2 to Monday Nov 16: every weekday twice.
  @since ~N[2026-11-02 00:00:00]
  @until ~N[2026-11-16 00:00:00]

  test "a cell is the active people of an average day of that weekday, each person once an hour" do
    hours = [
      # Monday 9h: ana on both Mondays, bo on one. ana twice in one hour
      # (two teams) counts once.
      {"api", "ana@acme.dev", ~N[2026-11-02 09:00:00.000000]},
      {"web", "ana@acme.dev", ~N[2026-11-02 09:00:00.000000]},
      {"api", "ana@acme.dev", ~N[2026-11-09 09:00:00.000000]},
      {"api", "bo@acme.dev", ~N[2026-11-09 09:00:00.000000]},
      # Saturday 10h: one person on one Saturday.
      {"api", "bo@acme.dev", ~N[2026-11-14 10:00:00.000000]}
    ]

    grid = PeopleViz.week_grid(hours, @since, @until)

    assert grid.cells == %{{1, 9} => 1.5, {6, 10} => 0.5}
    assert grid.peak == {1, 9, 1.5}
    assert grid.weekend == 0.25

    assert PeopleViz.week_text(grid) ==
             "The busiest hour is Monday at 9h, with 1.5 active people on average. Weekends have 25% of the active hours."
  end

  test "without active hours there is no peak and no headline" do
    grid = PeopleViz.week_grid([], @since, @until)
    assert grid.peak == nil
    assert PeopleViz.week_text(grid) == nil
  end
end
