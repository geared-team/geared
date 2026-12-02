defmodule Geared.Analytics.SessionDriversTest do
  use ExUnit.Case, async: true

  alias Geared.Analytics.{SessionDrivers, Stats}

  # `n` sessions of work type `type` with the practice `flag` (true, false
  # or nil for no signal), each with `deliveries` and a cost of $1 for each
  # delivery.
  defp sessions(n, type, flag, opts \\ []) do
    deliveries = Keyword.get(opts, :deliveries, 1)

    for _ <- 1..n//1 do
      %{
        type: type,
        cost: deliveries * 1.0,
        hours: 1.0,
        deliveries: deliveries,
        delivered: min(deliveries, 1),
        signals: if(flag == nil, do: %{}, else: %{skill: flag})
      }
    end
  end

  describe "compare/2" do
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
      # 60 sessions on each side: all delivered with the skill, 40 without.
      rows =
        sessions(60, "code", true) ++
          sessions(40, "code", false) ++ sessions(20, "code", false, deliveries: 0)

      %{effects: %{delivery_rate: clear}} =
        SessionDrivers.compare(rows, SessionDrivers.practice(:skill))

      assert_in_delta clear.difference, 1 / 3, 1.0e-9
      assert clear.low > 0
      assert clear.high > clear.difference

      # Each session delivered on both sides: no difference, and the band
      # includes 0.
      %{effects: %{delivery_rate: none}} =
        SessionDrivers.compare(
          sessions(60, "code", true) ++ sessions(60, "code", false),
          SessionDrivers.practice(:skill)
        )

      assert none.difference == 0.0
      assert none.low < 0 and none.high > 0
    end

    test "a small side keeps its own count of trials in the interval" do
      # One work type: 300 sessions with the skill, 270 delivered, against
      # 30 without, 21 delivered. The 30 sessions have the weight 10, but
      # the interval is the plain Newcombe interval of 300 and 30 sessions.
      rows =
        sessions(270, "code", true) ++
          sessions(30, "code", true, deliveries: 0) ++
          sessions(21, "code", false) ++ sessions(9, "code", false, deliveries: 0)

      %{effects: %{delivery_rate: e}} =
        SessionDrivers.compare(rows, SessionDrivers.practice(:skill))

      {lt, ut} = Stats.wilson(0.9, 300, 1.96)
      {lc, uc} = Stats.wilson(0.7, 30, 1.96)

      assert_in_delta e.difference, 0.2, 1.0e-9
      assert_in_delta e.low, 0.2 - :math.sqrt((0.9 - lt) ** 2 + (uc - 0.7) ** 2), 1.0e-9
      assert_in_delta e.high, 0.2 + :math.sqrt((ut - 0.9) ** 2 + (0.7 - lc) ** 2), 1.0e-9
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
