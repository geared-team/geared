defmodule Geared.Analytics.StagesTest do
  use Geared.DataCase, async: true

  alias Geared.{Holidays, Ingest}
  alias Geared.Analytics.Stages
  alias Geared.Holidays.Setting

  test "the stages start at 1, 2, 8 and 16 active days, then lapsed and not started" do
    assert Enum.map([1, 2, 7, 8, 15, 16, 28], &Stages.stage(&1, false)) ==
             ~w(tried occasional occasional regular regular daily daily)

    # Active days in the window decide, whatever came before.
    assert Stages.stage(1, true) == "tried"
    assert Stages.stage(0, true) == "lapsed"
    assert Stages.stage(0, false) == "not_started"
  end

  test "the page text reads the cut points from the config" do
    assert Stages.cuts_text() ==
             "tried (1), occasional (2 to 7), regular (8 to 15) and daily (16 or more)"
  end

  # Brazil has public holidays on Nov 2, Nov 15 and Nov 20, 2026.
  @last ~D[2026-11-25]
  @brazil Holidays.dates(%Setting{country: "BR"}, ~D[2026-01-01], ~D[2026-12-31])

  defp count(dates, active), do: Enum.count(dates, &MapSet.member?(active, &1))

  test "an idle public holiday is not a counted day, so the window goes back one day for it" do
    none = MapSet.new()

    # Without a region, the window is the 28 dates from Oct 29.
    current = Stages.window(none, none, @last)
    assert {List.last(current), length(current)} == {~D[2026-10-29], 28}

    # Three idle holidays move the start back three days.
    current = Stages.window(none, @brazil, @last)
    assert {List.last(current), length(current)} == {~D[2026-10-26], 28}
    refute ~D[2026-11-20] in current

    # A person active only on Oct 27 is lapsed without a region and tried with it.
    oct27 = MapSet.new([~D[2026-10-27]])
    assert oct27 |> Stages.window(none, @last) |> count(oct27) == 0
    assert oct27 |> Stages.window(@brazil, @last) |> count(oct27) == 1

    # A holiday with an active day counts as a normal active day, so it
    # does not move the window.
    worked = MapSet.new([~D[2026-10-26], ~D[2026-11-20]])
    current = Stages.window(worked, @brazil, @last)
    assert ~D[2026-11-20] in current
    assert {List.last(current), count(current, worked)} == {~D[2026-10-27], 1}
  end

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp prompt(email, at) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => [
                    attr("session.id", "s-#{email}"),
                    attr("user.email", email),
                    attr("prompt_length", "40")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  test "the stage of a person uses the holiday region of the install" do
    prompt("ana@acme.dev", ~U[2026-10-27 12:00:00Z])

    filters = %{
      since: ~U[2026-10-27 00:00:00Z],
      until: ~U[2026-11-26 00:00:00Z],
      teams: :all,
      person: nil,
      agent: nil
    }

    assert Stages.people(filters, %{})["ana@acme.dev"].stage == "lapsed"

    {:ok, _} = Holidays.save_setting(%{"country" => "BR"})
    assert %{stage: "tried", days: 1} = Stages.people(filters, %{})["ana@acme.dev"]
  end
end
