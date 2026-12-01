defmodule Geared.Analytics.SessionDriversTest do
  use ExUnit.Case, async: true

  alias Geared.Analytics.{SessionDrivers, Stats}

  # `n` sessions of work type `type` with the practice `flag` (true, false
  # or nil for no signal), each with `deliveries` and `escapes` and a cost
  # of $1 for each delivery. The same flag puts a session in the
  # configuration group of the fingerprint "in", out of it with "out", or
  # gives it no fingerprint.
  defp sessions(n, type, flag, opts \\ []) do
    deliveries = Keyword.get(opts, :deliveries, 1)

    for _ <- 1..n//1 do
      %{
        type: type,
        cost: deliveries * 1.0,
        hours: 1.0,
        deliveries: deliveries,
        delivered: min(deliveries, 1),
        escapes: Keyword.get(opts, :escapes, 0),
        signals: if(flag == nil, do: %{}, else: %{skill: flag}),
        configs:
          case flag do
            true -> ["in", "in-too"]
            false -> ["out"]
            nil -> []
          end
      }
    end
  end

  describe "compare/2" do
    test "a configuration group gets the gate, the interval and the values of a practice" do
      group = SessionDrivers.config_group(%{id: 7, name: "new rules", fingerprints: ["in"]})
      skill = SessionDrivers.practice(:skill)

      splits = [
        sessions(29, "code", true) ++ sessions(40, "code", false),
        sessions(9, "code", true) ++
          sessions(21, "code", true, deliveries: 0) ++ sessions(30, "code", false),
        sessions(40, "code", true) ++
          sessions(20, "code", false) ++
          sessions(20, "code", false, escapes: 1) ++
          sessions(5, "chat", nil)
      ]

      for rows <- splits do
        same = [:gate, :effects, :with, :without, :known, :dropped]
        g = SessionDrivers.compare(rows, group)
        assert Map.take(g, same) == Map.take(SessionDrivers.compare(rows, skill), same)
        assert %{key: "group-7", label: "new rules", kind: :config_group} = g
      end

      assert %{gate: :ok, effects: %{escape_rate: %{high: high}}} =
               SessionDrivers.compare(List.last(splits), group)

      assert high < 0
    end

    test "an effect needs 30 sessions and 10 deliveries on each side" do
      with_ = sessions(29, "code", true)
      without = sessions(40, "code", false)

      assert %{gate: {:sessions, 1, :with}, effects: effects} =
               SessionDrivers.compare(with_ ++ without, SessionDrivers.practice(:skill))

      assert effects == %{}

      # No session with the practice: both sides are empty after the match,
      # and the sessions with it are missing.
      assert %{gate: {:sessions, 30, :with}} =
               SessionDrivers.compare(without, SessionDrivers.practice(:skill))

      assert %{gate: :ok} =
               SessionDrivers.compare(
                 sessions(1, "code", true) ++ with_ ++ without,
                 SessionDrivers.practice(:skill)
               )

      # 30 sessions on each side, but only 9 deliveries with the skill.
      few =
        sessions(9, "code", true) ++
          sessions(21, "code", true, deliveries: 0) ++ sessions(30, "code", false)

      assert %{gate: {:deliveries, 1, :with}, with: %{sessions: 30, deliveries: 9}} =
               SessionDrivers.compare(few, SessionDrivers.practice(:skill))

      enough =
        sessions(10, "code", true) ++
          sessions(20, "code", true, deliveries: 0) ++ sessions(30, "code", false)

      assert %{gate: :ok} = SessionDrivers.compare(enough, SessionDrivers.practice(:skill))
    end

    test "the sessions without the practice count with the work type mix of the sessions with it" do
      # Code sessions deliver one time in two, chat sessions never. With the
      # skill: mostly code. Without: mostly chat. A pooled delivery rate is
      # 40% against 10%, but in each work type the two sides are equal.
      code = fn n, flag ->
        sessions(n, "code", flag) ++ sessions(n, "code", flag, deliveries: 0)
      end

      rows =
        code.(20, true) ++
          sessions(10, "chat", true, deliveries: 0) ++
          code.(10, false) ++
          sessions(80, "chat", false, deliveries: 0) ++
          sessions(5, "research", true) ++
          sessions(3, "chat", nil)

      result = SessionDrivers.compare(rows, SessionDrivers.practice(:skill))

      # Research has no session without the skill, so it drops out. The
      # sessions without the signal are on neither side.
      assert %{known: 155, dropped: 5, with: %{sessions: 50}, without: %{sessions: 100}} = result
      assert_in_delta result.with.values.delivery_rate, 0.4, 1.0e-9
      assert_in_delta result.without.values.delivery_rate, 0.4, 1.0e-9
      assert_in_delta result.effects.delivery_rate.difference, 0.0, 1.0e-9
    end

    test "the interval excludes zero for a clear difference and includes it for none" do
      # 60 deliveries on each side: none escaped with the skill, 20 without.
      rows =
        sessions(60, "code", true) ++
          sessions(40, "code", false) ++ sessions(20, "code", false, escapes: 1)

      %{effects: %{escape_rate: escape, delivery_rate: delivery}} =
        SessionDrivers.compare(rows, SessionDrivers.practice(:skill))

      assert_in_delta escape.difference, -1 / 3, 1.0e-9
      assert escape.high < 0
      assert escape.low < escape.difference

      # Each session delivered on both sides: no difference, and the band
      # includes 0.
      assert delivery.difference == 0.0
      assert delivery.low < 0 and delivery.high > 0
    end

    test "a small side keeps its own count of trials in the interval" do
      # One work type: 300 sessions with the skill, 30 escaped, against 30
      # without, 9 escaped. The 30 sessions have the weight 10, but the
      # interval is the plain Newcombe interval of 300 and 30 deliveries.
      rows =
        sessions(270, "code", true) ++
          sessions(30, "code", true, escapes: 1) ++
          sessions(21, "code", false) ++ sessions(9, "code", false, escapes: 1)

      %{effects: %{escape_rate: e}} =
        SessionDrivers.compare(rows, SessionDrivers.practice(:skill))

      {lt, ut} = Stats.wilson(0.1, 300, 1.96)
      {lc, uc} = Stats.wilson(0.3, 30, 1.96)

      assert_in_delta e.difference, -0.2, 1.0e-9
      assert_in_delta e.low, -0.2 - :math.sqrt((0.1 - lt) ** 2 + (uc - 0.3) ** 2), 1.0e-9
      assert_in_delta e.high, -0.2 + :math.sqrt((ut - 0.1) ** 2 + (0.3 - lc) ** 2), 1.0e-9
    end

    test "a prompt band compares with the other bands, a session without prompts with none" do
      band = fn i -> %{hd(sessions(1, "code", nil)) | signals: %{prompt_length: i}} end
      rows = [band.(0), band.(2), band.(3), band.(5), hd(sessions(1, "code", nil))]

      assert %{known: 4, with: %{sessions: 2}, without: %{sessions: 2}} =
               SessionDrivers.compare(rows, SessionDrivers.practice(:short_prompts))

      assert %{with: %{sessions: 1}, without: %{sessions: 3}} =
               SessionDrivers.compare(rows, SessionDrivers.practice(:long_prompts))
    end
  end
end
