defmodule Geared.Analytics.AttentionFlowTest do
  # The minimum of turns is application config, and the tests run the
  # rollup job, so they do not run at the same time as others.
  use Geared.DataCase, async: false

  import Geared.SankeyAssertions

  alias Geared.{Ingest, Rollups}
  alias Geared.Analytics.{AttentionFlow, Timing, TurnClasses}

  @sha "b07bb86e0c7a1d2e3f4a5b6c7d8e9f0a1b2c3d4e"

  setup do
    min_turns(1)
    t0 = DateTime.add(DateTime.utc_now(), -7200) |> DateTime.truncate(:second)

    %{
      at: &DateTime.add(t0, &1 * 60),
      # The window starts an hour before the first prompt, so the 15
      # minutes before it count whole.
      filters: %{
        since: DateTime.add(t0, -3600),
        until: DateTime.utc_now(),
        teams: :all,
        agent: nil,
        person: nil
      }
    }
  end

  # A hook event as the client sends it, for the person `who`.
  defp hook(session, event, at, extra, who) do
    Ingest.hook(
      Map.merge(
        %{"session_id" => session, "hook_event_name" => event, "user_email" => who},
        extra
      ),
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(at)}",
        "x-geared-team" => "platform",
        "x-geared-repo" => "git@github.com:acme/api.git",
        "x-geared-head" => @sha
      }
    )
  end

  # A typed prompt of 20 to 99 characters: an Instruct turn (steering).
  defp prompt(session, at, who, features \\ %{}) do
    hook(
      session,
      "UserPromptSubmit",
      at,
      Map.merge(
        %{
          "prompt_id" => "#{session}-#{DateTime.to_unix(at)}",
          "prompt_origin" => "human",
          "prompt_length" => 40,
          "permission_mode" => "default",
          "own_length" => "20-99",
          "paste_ratio" => "none",
          "paste_estimated" => false,
          "structure" => [],
          "ack" => "none"
        },
        features
      ),
      who
    )
  end

  defp stop(session, at, who) do
    hook(
      session,
      "Stop",
      at,
      %{
        "permission_mode" => "default",
        "background_tasks" => 0,
        "session_crons" => 0,
        "ended_with_question" => false
      },
      who
    )
  end

  defp pull_request(session, number, who, attrs) do
    hook(
      session,
      "PostToolUse",
      DateTime.utc_now(),
      %{
        "tool_use_id" => "#{session}-pr-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/acme/api/pull/#{number}"}
      },
      who
    )

    Geared.Fixtures.pull_request!(
      Map.merge(
        %{
          url: "https://github.com/acme/api/pull/#{number}",
          repo: "acme/api",
          number: number,
          state: "merged",
          merge_commit_sha: "m#{number}",
          opened_at: DateTime.add(DateTime.utc_now(:second), -86_400),
          merged_at: DateTime.add(DateTime.utc_now(:second), -3600),
          synced_at: DateTime.utc_now(:second)
        },
        attrs
      )
    )
  end

  # A hand decision through OpenTelemetry, as Claude Code sends it.
  defp decision(session, at, who, source) do
    attr = &%{"key" => &1, "value" => %{"stringValue" => &2}}

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr.("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.tool_decision"},
                  "attributes" => [
                    attr.("session.id", session),
                    attr.("user.email", who),
                    attr.("tool_name", "Bash"),
                    attr.("decision", "accept"),
                    attr.("source", source),
                    attr.("tool_use_id", "#{session}-#{DateTime.to_unix(at)}")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp minutes(hours), do: hours * 60

  # The flow before the rollup job (raw rows) and after it (stored rows).
  # Stage 1 of the flow equals the human hours of the overview and the
  # value of the band at 15 minutes.
  defp flows(f, check) do
    for run <- [:raw, :stored] do
      if run == :stored, do: Rollups.run()
      flow = AttentionFlow.flow(f)
      assert %{chart: chart} = flow
      assert_conserved(chart)
      assert_in_delta chart.total * 3600, Timing.human_seconds(f).total, 1.0e-6
      assert_in_delta Timing.band(f, [900])[900] / 3600, chart.total, 1.0e-6
      check.(flow)
    end
  end

  test "steering beats agent running in parallel sessions, and no hour counts twice", %{
    at: at,
    filters: f
  } do
    # Session a: one long turn from minute 0 to 30 with no human action
    # after the prompt, no commit. Agent running stops 15 minutes after
    # the prompt.
    prompt("a", at.(0), "ana@acme.com")
    stop("a", at.(30), "ana@acme.com")

    # Session b: a turn from 5 to 6, a wait from 6 to 10 that a typed
    # prompt ends (steering), and a turn from 10 to 12. It has a merged
    # pull request that was reverted, and one that holds.
    prompt("b", at.(5), "ana@acme.com")
    stop("b", at.(6), "ana@acme.com")
    prompt("b", at.(10), "ana@acme.com")
    stop("b", at.(12), "ana@acme.com")
    pull_request("b", 1, "ana@acme.com", %{reverted_at: DateTime.utc_now(:second)})
    pull_request("b", 2, "ana@acme.com", %{})

    # The lead-ins steer: a from -15 to 0, b from -10 to 5 and from -5 to
    # 10. -15 to -10: a steers. -10 to 0: a and b steer, half each. 0 to
    # 10: b steers, and a runs below it. 10 to 12: both run. 12 to 15: a
    # runs. 15 to 30: a runs past the cap, so this time is only in the
    # upper bound.
    flows(f, fn flow ->
      %{chart: chart} = flow
      assert_in_delta minutes(chart.total), 30.0, 1.0e-6

      activity = column(chart, 1)
      assert Map.keys(activity) |> Enum.sort() == ["running", "steering"]
      assert_in_delta minutes(activity["steering"]), 25.0, 1.0e-6
      assert_in_delta minutes(activity["running"]), 5.0, 1.0e-6
      assert_in_delta minutes(flow.uncapped_hours), 20.0, 1.0e-6

      # b owns 5 + 10 + 1 minutes, a owns the rest.
      sessions = column(chart, 2)
      assert_in_delta minutes(sessions["delivered"]), 16.0, 1.0e-6
      assert_in_delta minutes(sessions["none"]), 14.0, 1.0e-6

      # The hours of b split evenly across its two deliveries.
      outcome = column(chart, 3)
      assert_in_delta minutes(outcome["escaped"]), 8.0, 1.0e-6
      assert_in_delta minutes(outcome["clean"]), 8.0, 1.0e-6

      # At 5 minutes: a from -5 to 5, and b fills 5 to 12. At 30 minutes:
      # a from -30 to 30.
      assert_in_delta minutes(flow.band[300]), 17.0, 1.0e-6
      assert_in_delta minutes(flow.band[1800]), 60.0, 1.0e-6
    end)
  end

  test "agent running lasts until 15 minutes after the last human action", %{
    at: at,
    filters: f
  } do
    # A turn from 0 to 60 with a decision by hand at 30. The time from 45
    # to 60 is past the cap. The gap of 30 minutes from the prompt to the
    # decision still counts, because the cap starts at the last action.
    prompt("a", at.(0), "ana@acme.com")
    decision("a", at.(30), "ana@acme.com", "user_temporary")
    stop("a", at.(60), "ana@acme.com")

    # A decision by a rule is not a human action: 0 to 15 only.
    prompt("b", at.(0), "bo@acme.com")
    decision("b", at.(30), "bo@acme.com", "config")
    stop("b", at.(60), "bo@acme.com")

    # Each also has the 15 minutes before the prompt.
    flows(f, fn flow ->
      assert_in_delta minutes(flow.chart.total), 15.0 + 45.0 + 15.0 + 15.0, 1.0e-6
      assert_in_delta minutes(flow.uncapped_hours), 120.0, 1.0e-6
    end)
  end

  test "a prompt that an agent started has no lead-in", %{
    at: at,
    filters: f
  } do
    # Claude Code: the first turn ends with a session cron, so the cron can
    # have started the prompt at 5. That turn has no human action, so it has
    # no lead-in.
    prompt("a", at.(0), "ana@acme.com")

    hook(
      "a",
      "Stop",
      at.(2),
      %{"background_tasks" => 0, "session_crons" => 1, "ended_with_question" => false},
      "ana@acme.com"
    )

    prompt("a", at.(5), "ana@acme.com")
    stop("a", at.(7), "ana@acme.com")
    prompt("a", at.(10), "ana@acme.com")
    stop("a", at.(11), "ana@acme.com")

    # Cursor sends no prompt ID, so every prompt starts a turn. The client
    # marks a hand-back of a subagent with its origin.
    cursor = fn event, minute, extra ->
      Ingest.hook(
        Map.merge(
          %{
            "conversation_id" => "c",
            "hook_event_name" => event,
            "user_email" => "bo@acme.com"
          },
          extra
        ),
        %{"x-geared-agent" => "cursor", "x-geared-time" => "#{DateTime.to_unix(at.(minute))}"}
      )
    end

    cursor.("beforeSubmitPrompt", 0, %{"prompt_origin" => "human", "prompt_length" => 40})
    cursor.("stop", 1, %{"status" => "completed"})
    cursor.("beforeSubmitPrompt", 4, %{"prompt_origin" => "agent", "prompt_length" => 400})
    cursor.("stop", 6, %{"status" => "completed"})

    # a: the lead-in from -15, the turn to 2, then the lead-in of the typed
    # prompt from -5 to 10 and its turn to 11. The prompt at 5 has no
    # lead-in. c: the lead-in from -15 (Other, a neutral class) and 0 to 1.
    flows(f, fn flow ->
      assert_in_delta minutes(flow.chart.total), 26.0 + 16.0, 1.0e-6
      activity = column(flow.chart, 1)
      assert_in_delta minutes(activity["steering"]), 25.0, 1.0e-6
      assert_in_delta minutes(activity["other"]), 15.0, 1.0e-6
      assert_in_delta minutes(activity["running"]), 1.0 + 1.0, 1.0e-6
    end)

    classes =
      Rollups.all("session_turns", f, "SELECT * FROM rows ORDER BY session_id, started_at")
      |> Enum.map(&{&1.session_id, &1.agent_started, TurnClasses.classify(&1)})

    assert [
             {"a", false, "instruct"},
             {"a", true, "agent_started"},
             {"a", false, "instruct"},
             {"c", false, _},
             {"c", true, "agent_started"}
           ] = classes
  end

  test "a lead-in at the end of the period keeps the class of its real prompt", %{
    at: at,
    filters: f
  } do
    f = %{f | until: at.(20)}

    # A turn from 10 to 18, with a lead-in from -5. The typed prompt at 23
    # is after the end of the period, so the period has 12 minutes of its
    # lead-in, from 8. That lead-in steers over the turn from 10 to 18.
    prompt("a", at.(10), "ana@acme.com")
    stop("a", at.(18), "ana@acme.com")
    prompt("a", at.(23), "ana@acme.com")
    stop("a", at.(24), "ana@acme.com")

    flows(f, fn flow ->
      activity = column(flow.chart, 1)
      assert Map.keys(activity) == ["steering"]
      assert_in_delta minutes(activity["steering"]), 25.0, 1.0e-6
    end)

    # The prompt after the period is not a turn of the period.
    assert AttentionFlow.flow(f).turns == 1
  end

  test "a session end counts the 15 minutes before it", %{at: at, filters: f} do
    # What the client sends for the last lines of
    # tests/fixtures/claude_code_hooks.jsonl of geared-team/geared-cli: a turn end, an
    # idle_prompt notification about 60 s later, and the session end.
    prompt("a", at.(0), "ana@acme.com")
    stop("a", at.(3), "ana@acme.com")
    hook("a", "Notification", at.(4), %{"notification_type" => "idle_prompt"}, "ana@acme.com")
    hook("a", "SessionEnd", at.(8), %{}, "ana@acme.com")

    # A session end after 20 minutes counts its last 15.
    prompt("b", at.(0), "bo@acme.com")
    stop("b", at.(3), "bo@acme.com")
    hook("b", "SessionEnd", at.(23), %{}, "bo@acme.com")

    # a: the close from -7 to 8 is Other, over the turn from 0 to 3. b:
    # the turn runs from 0 to 3, and the close is Other from 8 to 23.
    flows(f, fn flow ->
      activity = column(flow.chart, 1)
      assert_in_delta minutes(activity["steering"]), 15.0 + 15.0, 1.0e-6
      assert_in_delta minutes(activity["other"]), 8.0 + 15.0, 1.0e-6
      assert_in_delta minutes(activity["running"]), 3.0, 1.0e-6
      assert flow.waits == %{flagged: 1, idle: 1}
    end)

    assert %{waits: 1, wait_seconds: 300.0} = Timing.prompts(f)
  end

  test "a tie at the top splits evenly, and a lead-in before a relay prompt is relaying" do
    none = %{ls: nil, le: nil, rs: nil, rf: nil, cs: nil, ce: nil, own: nil}
    run = &%{none | rs: &1, rf: &2}
    relay = &%{none | ls: &1, le: &2, own: "relay"}

    seconds =
      AttentionFlow.sweep([
        # x: a turn from 0 to 100, then a relay prompt with a lead-in from
        # 100 to 160. A second lead-in of x from 120 overlaps it, and x
        # still counts once.
        %{sid: "x", who: "p", turns: [run.(0, 100), relay.(100, 160), relay.(120, 160)]},
        # y: a turn from 50 to 100, then a lead-in from 100 to 160.
        %{sid: "y", who: "p", turns: [run.(50, 100), relay.(100, 160)]},
        # z: another person at the same time counts on their own.
        %{sid: "z", who: "q", turns: [run.(0, 160)]}
      ])

    assert seconds == %{
             {1, "x"} => 75.0,
             {1, "y"} => 25.0,
             {3, "x"} => 30.0,
             {3, "y"} => 30.0,
             {1, "z"} => 160.0
           }
  end

  test "one person with fewer turns than the minimum shows the flow", %{at: at, filters: f} do
    prompt("a", at.(0), "ana@acme.com")
    stop("a", at.(30), "ana@acme.com")
    min_turns(2)

    assert %{turns: 1, chart: %{total: total}} = AttentionFlow.flow(f)
    assert total > 0

    # A period without turns gives an empty flow.
    empty = %{f | since: DateTime.add(f.since, -3600), until: f.since}
    assert %{turns: 0, chart: chart} = AttentionFlow.flow(empty)
    assert chart.total == 0
  end
end
