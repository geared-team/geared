defmodule Geared.Analytics.SessionDriversTest do
  use Geared.DataCase, async: true

  @moduletag :pull_requests

  alias Geared.Ingest
  alias Geared.Analytics.{SessionDrivers, Timing}

  # `n` sessions of work type `type` with the practice `flag` (true, false
  # or nil for no signal), each with `deliveries` and `escapes` and a cost
  # of $1 for each delivery.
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
        signals: if(flag == nil, do: %{}, else: %{skill: flag})
      }
    end
  end

  describe "compare/2" do
    test "an effect needs 30 sessions and 10 deliveries on each side" do
      with_ = sessions(29, "code", true)
      without = sessions(40, "code", false)

      assert %{gate: {:sessions, 1, :with}, effects: effects} =
               SessionDrivers.compare(with_ ++ without, :skill)

      assert effects == %{}

      # No session with the practice: both sides are empty after the match,
      # and the sessions with it are missing.
      assert %{gate: {:sessions, 30, :with}} = SessionDrivers.compare(without, :skill)

      assert %{gate: :ok} =
               SessionDrivers.compare(sessions(1, "code", true) ++ with_ ++ without, :skill)

      # 30 sessions on each side, but only 9 deliveries with the skill.
      few =
        sessions(9, "code", true) ++
          sessions(21, "code", true, deliveries: 0) ++ sessions(30, "code", false)

      assert %{gate: {:deliveries, 1, :with}, with: %{sessions: 30, deliveries: 9}} =
               SessionDrivers.compare(few, :skill)

      enough =
        sessions(10, "code", true) ++
          sessions(20, "code", true, deliveries: 0) ++ sessions(30, "code", false)

      assert %{gate: :ok} = SessionDrivers.compare(enough, :skill)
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

      result = SessionDrivers.compare(rows, :skill)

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
        SessionDrivers.compare(rows, :skill)

      assert_in_delta escape.difference, -1 / 3, 1.0e-9
      assert escape.high < 0
      assert escape.low < escape.difference

      # Each session delivered on both sides: no difference, and the band
      # includes 0.
      assert delivery.difference == 0.0
      assert delivery.low < 0 and delivery.high > 0
    end

    test "a prompt band compares with the other bands, a session without prompts with none" do
      band = fn i -> %{hd(sessions(1, "code", nil)) | signals: %{prompt_length: i}} end
      rows = [band.(0), band.(2), band.(3), band.(5), hd(sessions(1, "code", nil))]

      assert %{known: 4, with: %{sessions: 2}, without: %{sessions: 2}} =
               SessionDrivers.compare(rows, :short_prompts)

      assert %{with: %{sessions: 1}, without: %{sessions: 3}} =
               SessionDrivers.compare(rows, :long_prompts)
    end
  end

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  # One interactive Claude Code session of `email`: a prompt `hours_ago`
  # hours before now, a model request `seconds` later and one call of each
  # tool in `tools`.
  defp session(id, email, hours_ago, tools, seconds \\ 600) do
    at = DateTime.add(DateTime.utc_now(), -hours_ago * 3600)

    record = fn name, offset, extra ->
      %{
        "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, offset), :nanosecond)}",
        "body" => %{"stringValue" => "claude_code.#{name}"},
        "attributes" => [attr("session.id", id), attr("user.email", email)] ++ extra
      }
    end

    records =
      [
        record.("user_prompt", 0, [attr("prompt_length", "40")]),
        record.("api_request", seconds, [attr("request_id", "r-#{id}"), attr("cost_usd", "2.0")])
      ] ++
        for {tool, i} <- Enum.with_index(tools) do
          record.("tool_result", 30 + i, [
            attr("tool_name", tool),
            attr("success", "true"),
            attr("tool_use_id", "#{id}-#{i}")
          ])
        end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  defp merged(session, number) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "pr_urls" => ["https://github.com/acme/web/pull/#{number}"]
      },
      %{"x-geared-agent" => "claude_code"}
    )

    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/web/pull/#{number}",
      repo: "acme/web",
      number: number,
      state: "merged",
      opened_at: DateTime.add(now, -86_400),
      merged_at: DateTime.add(now, -3600),
      closed_at: DateTime.add(now, -3600),
      synced_at: now
    })
  end

  test "sessions/1: the work type, the signals, the deliveries and the human time of each session" do
    # a1 and a2 of ana run at the same time. a1 edits a file and merges a
    # pull request. a3 only reads, alone, a day later.
    session("a1", "ana@acme.dev", 3, ["Edit", "Skill"])
    session("a2", "ana@acme.dev", 3, ["Read"], 300)
    session("a3", "ana@acme.dev", 27, ["Read"])
    merged("a1", 1)

    now = DateTime.utc_now()

    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      person: nil,
      agent: nil
    }

    rows = Map.new(SessionDrivers.sessions(filters), &{&1.root, &1})

    assert %{type: "code", deliveries: 1, delivered: 1, escapes: 0, cost: 2.0} = rows["a1"]
    assert %{type: "reading", deliveries: 0, delivered: 0} = rows["a2"]
    assert %{skill: true, parallel: true} = rows["a1"].signals
    assert %{skill: false, parallel: true} = rows["a2"].signals
    assert %{parallel: false} = rows["a3"].signals
    # No turn sends a permission mode, so plan mode is not known.
    refute Map.has_key?(rows["a1"].signals, :plan)

    # While a1 and a2 run, each one gets half of the time. So the sessions
    # add up to the human time of ana.
    human = Timing.human_seconds(filters).people["ana@acme.dev"]
    assert human > 0
    assert_in_delta Enum.sum_by(Map.values(rows), & &1.hours) * 3600, human, 1.0e-6
    assert rows["a2"].hours < rows["a3"].hours / 2 + 1.0e-9
  end
end
