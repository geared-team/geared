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

  test "the previous rolling period ends at the current start and keeps the page filters" do
    range = %{
      parse(%{"range" => "7d"})
      | path: "/spend",
        query: %{"team" => "growth", "range" => "7d"}
    }

    url = URI.parse(DateRange.adjacent(range, -1))
    assert url.path == "/spend"
    assert %{"team" => "growth", "range" => "7d~1"} = params = URI.decode_query(url.query)
    earlier = parse(params)
    assert window(earlier).until == window(range).since
    refute DateRange.live?(earlier)
    assert DateRange.query(earlier) == %{range: "7d~1"}

    assert DateRange.adjacent(%{earlier | path: "/spend", query: params}, 1) ==
             "/spend?range=7d&team=growth"
  end

  test "the label omits an exclusive midnight and includes the hour before a daylight saving change" do
    range = DateRange.parse(%{"range" => "7d"}, "30d", ~U[2026-11-27 03:00:00Z])
    assert {range.from, range.to} == {~D[2026-11-20], ~D[2026-11-26]}
    Application.put_env(:geared, :timezone, "America/New_York")
    now = ~U[2026-03-12 04:30:00Z]
    range = DateRange.parse(%{"range" => "7d"}, "30d", now)
    assert {range.from, range.to} == {~D[2026-03-04], ~D[2026-03-12]}
    filters = DateRange.filters(range, %{}, now: now)
    assert DateTime.diff(filters.until, filters.since, :hour) == 168
  end

  test "previous calendar periods keep whole local days and months" do
    Application.put_env(:geared, :timezone, "America/New_York")
    custom = parse(%{"from" => "2026-03-06", "to" => "2026-03-12"})
    assert DateTime.diff(window(custom).until, window(custom).since, :hour) == 167

    assert DateRange.adjacent(%{custom | path: "/", query: %{}}, -1) ==
             "/?from=2026-02-27&to=2026-03-05"

    month = parse(%{"range" => "last-month~1"})
    assert {month.from, month.to} == {~D[2026-09-01], ~D[2026-09-30]}
    assert window(month).until == window(parse(%{"range" => "last-month"})).since
  end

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
    assert DateRange.trailing(range, "7 days") == "7 days to Nov 8"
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

  describe "the month presets" do
    @access %{teams: :all, chosen_teams: nil, person: nil, agent: nil, visible: :all}

    defp event(at) do
      Geared.Activity.insert(Geared.Activity.Event, [
        %{
          source: "import",
          source_key: "e-#{DateTime.to_unix(at)}",
          agent: "claude_code",
          name: "test",
          kind: "request",
          session_id: "s1",
          time: DateTime.add(at, 0, :microsecond),
          data: %{},
          attributes: %{}
        }
      ])
    end

    defp month_window(key) do
      range = parse(%{"range" => key})
      filters = DateRange.filters(range, @access, now: @now)
      previous = Geared.Analytics.previous_window(filters)

      {range, Map.take(filters, [:since, :until]),
       previous && Map.take(previous, [:since, :until])}
    end

    test "This month runs from the first local day to now, and compares with the same days of the month before" do
      event(~U[2026-09-20 12:00:00Z])
      event(DateTime.add(@now, -60))

      {range, window, previous} = month_window("this-month")
      assert {range.from, range.to} == {~D[2026-11-01], ~D[2026-11-27]}
      assert window == %{since: ~U[2026-11-01 03:00:00.000000Z], until: DateTime.add(@now, -59)}

      assert previous == %{
               since: ~U[2026-10-01 03:00:00.000000Z],
               until: ~U[2026-10-27 16:59:01.000000Z]
             }

      assert DateRange.live?(range)
      assert GearedWeb.PageAnswer.window_words(range) == "this month"

      assert GearedWeb.PageAnswer.previous_words(DateRange.filters(range, @access, now: @now)) ==
               "the same days of the month before"
    end

    test "Last month is the whole month before, and compares with the whole month before it" do
      event(~U[2026-09-20 12:00:00Z])
      event(DateTime.add(@now, -60))

      {range, window, previous} = month_window("last-month")
      assert {range.from, range.to} == {~D[2026-10-01], ~D[2026-10-31]}

      assert window == %{
               since: ~U[2026-10-01 03:00:00.000000Z],
               until: ~U[2026-11-01 03:00:00.000000Z]
             }

      # The data does not cover all of September.
      assert previous == nil
      refute DateRange.live?(range)
      assert range.stopped == nil
      assert DateRange.query(range) == %{range: "last-month"}
      assert GearedWeb.PageAnswer.window_words(range) == "in October"

      event(~U[2026-08-31 12:00:00Z])
      {_range, _window, previous} = month_window("last-month")

      assert previous == %{
               since: ~U[2026-09-01 03:00:00.000000Z],
               until: ~U[2026-10-01 03:00:00.000000Z]
             }
    end

    test "the months follow the newest event when the data stops" do
      event(~U[2026-07-01 12:00:00Z])
      # The newest event is on Oct 26, a month before now (Nov 27).
      event(~U[2026-10-26 10:00:00Z])

      {range, window, previous} = month_window("this-month")
      assert {range.from, range.to} == {~D[2026-10-01], ~D[2026-10-26]}
      assert window == %{since: ~U[2026-10-01 03:00:00.000000Z], until: ~U[2026-10-26 10:00:01Z]}

      assert previous == %{
               since: ~U[2026-09-01 03:00:00.000000Z],
               until: ~U[2026-09-26 10:00:01.000000Z]
             }

      assert range.stopped == ~D[2026-10-26]
      assert GearedWeb.PageAnswer.window_words(range) == "from Oct 1 to Oct 26"

      {range, window, _previous} = month_window("last-month")
      assert {range.from, range.to} == {~D[2026-09-01], ~D[2026-09-30]}

      assert window == %{
               since: ~U[2026-09-01 03:00:00.000000Z],
               until: ~U[2026-10-01 03:00:00.000000Z]
             }

      # September has data to its end, so it does not say that the data stops.
      assert range.stopped == nil
    end
  end

  describe "when the data stops 4 days before now" do
    @access %{teams: :all, chosen_teams: nil, person: nil, agent: nil, visible: :all}

    defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

    defp logs(records) do
      Geared.Ingest.ingest("logs", %{
        "resourceLogs" => [
          %{
            "resource" => %{"attributes" => [attr("team.name", "web")]},
            "scopeLogs" => [%{"logRecords" => records}]
          }
        ]
      })
    end

    defp record(name, email, at, extra) do
      %{
        "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
        "body" => %{"stringValue" => "claude_code.#{name}"},
        "attributes" => [attr("session.id", "s-#{email}"), attr("user.email", email) | extra]
      }
    end

    defp request(email, at, cost),
      do:
        record("api_request", email, at, [
          attr("request_id", "#{email}-#{DateTime.to_unix(at)}"),
          attr("cost_usd", "#{cost}")
        ])

    defp prompt(email, at), do: record("user_prompt", email, at, [attr("prompt_length", "40")])

    setup do
      now = ~U[2026-11-20 15:00:00Z]
      %{now: now, newest: DateTime.add(now, -4 * 86_400)}
    end

    test "a preset and the window before it end at the newest event, so steady spend does not fall",
         %{now: now, newest: newest} do
      # $10 each day for 64 days, up to the newest event.
      logs(for i <- 0..63, do: request("ana@acme.com", DateTime.add(newest, -i * 86_400), 10))

      range = DateRange.parse(%{"range" => "30d"}, "30d", now)
      filters = DateRange.filters(range, @access, now: now)

      # The window counts the newest event.
      assert filters.until == DateTime.add(newest, 1)
      assert filters.since == DateTime.add(filters.until, -30 * 86_400)
      assert Geared.Analytics.previous_window(filters).until == filters.since

      period = Geared.Analytics.period(filters)
      assert_in_delta period.overview.total.spend, 300.0, 0.001
      assert_in_delta period.previous.spend, 300.0, 0.001

      # The words name the last day of the data.
      day = newest |> DateTime.add(-3 * 3600) |> DateTime.to_date()
      assert range.stopped == day
      assert range.to == day
      refute DateRange.live?(range)

      assert DateRange.trailing(range, "7 days") ==
               "7 days to #{Calendar.strftime(day, "%b %-d")}"

      # A custom range keeps its days, and still says that the data stops.
      custom =
        DateRange.parse(
          %{"from" => "2000-01-01", "to" => Date.to_iso8601(range.today)},
          "30d",
          now
        )

      assert DateRange.filters(custom, @access, now: now).until == now
      assert custom.stopped == day
    end

    test "the adoption stage of a steady person does not drop", %{now: now, newest: newest} do
      # Active on 4 of each 7 days: 16 of the 28 days up to the newest
      # event (daily), but 15 of the 28 days up to now (regular).
      logs(
        for i <- 0..55,
            rem(i, 7) < 4,
            do: prompt("ana@acme.com", DateTime.add(newest, -i * 86_400))
      )

      filters =
        DateRange.filters(DateRange.parse(%{"range" => "30d"}, "30d", now), @access, now: now)

      assert %{stage: "daily", days: 16} =
               Geared.Analytics.Stages.people(filters, %{})["ana@acme.com"]
    end

    test "the silent source signal still looks back from now", %{now: now, newest: newest} do
      # 60 events, the newest more than 96 hours (the gate) before now.
      logs(for i <- 1..60, do: request("ana@acme.com", DateTime.add(newest, -i * 3600), 1))

      range = DateRange.parse(%{"range" => "7d"}, "7d", now)
      filters = DateRange.filters(range, @access, now: now)
      asked = DateRange.asked_until(range, now)

      assert [_] =
               GearedWeb.Review.alert_signals(filters, %{}, false, asked)
               |> Enum.filter(&String.starts_with?(&1.id, "silent-"))
    end
  end

  test "an empty card offers the newest days of its view, else a longer range" do
    range = %{
      parse(%{"range" => "7d"})
      | path: "/people",
        query: %{"range" => "7d", "team" => "web"}
    }

    # The team stopped on Nov 10, before the window: the 7 days to that day.
    stopped = %{
      range
      | view_until: %{at: ~U[2026-11-10 20:00:00Z], local: ~N[2026-11-10 17:00:00]}
    }

    assert DateRange.next_step(stopped) ==
             {"Show the 7 days to Nov 10", "/people?from=2026-11-04&team=web&to=2026-11-10"}

    # The data reaches into the window: the next longer preset.
    assert DateRange.next_step(range) == {"Show the last 14 days", "/people?range=14d&team=web"}

    # All time has no longer window.
    all = %{parse(%{"range" => "all"}) | path: "/people", query: %{"range" => "all"}}
    assert DateRange.next_step(all) == nil
  end
end
