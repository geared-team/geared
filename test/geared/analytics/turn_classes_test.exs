defmodule Geared.Analytics.TurnClassesTest do
  # The tests run the rollup job, which holds a lock until the end of the
  # test transaction, so they do not run at the same time as other job tests.
  use Geared.DataCase, async: false

  alias Geared.{Ingest, Rollups}
  alias Geared.Analytics.TurnClasses

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}

  defp log(name, session, at, attrs) do
    key = if String.starts_with?(name, "codex"), do: "conversation.id", else: "session.id"

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => name},
                  "attributes" => [
                    attr(key, session) | Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  # A hook event as the client sends it (`keep` in src/lib.rs of geared-team/geared-cli).
  defp hook(session, event, at, extra, agent \\ "claude_code") do
    Ingest.hook(
      Map.merge(%{"session_id" => session, "hook_event_name" => event}, extra),
      %{
        "x-geared-agent" => agent,
        "x-geared-time" => "#{DateTime.to_unix(at)}",
        "x-geared-team" => "platform"
      }
    )
  end

  # The features of a typed prompt of 20 to 99 characters.
  @typed %{
    "prompt_origin" => "human",
    "prompt_length" => 40,
    "permission_mode" => "default",
    "own_length" => "20-99",
    "paste_ratio" => "none",
    "paste_estimated" => true,
    "structure" => [],
    "ack" => "none"
  }

  defp prompt(session, at, features \\ %{}),
    do:
      hook(
        session,
        "UserPromptSubmit",
        at,
        Map.merge(@typed, Map.put(features, "prompt_id", "#{session}-#{DateTime.to_unix(at)}"))
      )

  defp stop(session, at, extra \\ %{}) do
    hook(
      session,
      "Stop",
      at,
      Map.merge(
        %{
          "permission_mode" => "default",
          "background_tasks" => 0,
          "session_crons" => 0,
          "ended_with_question" => false
        },
        extra
      )
    )
  end

  defp decision(session, at, tool, decision, source) do
    log("claude_code.tool_decision", session, at,
      tool_name: tool,
      decision: decision,
      source: source,
      tool_use_id: "#{session}-#{DateTime.to_unix(at)}"
    )
  end

  # A typed prompt at each start in `starts` (seconds), each with its
  # features, and a turn end 30 s later with its fields.
  defp turns(session, at, steps) do
    for {s, features, end_fields} <- steps do
      prompt(session, at.(s), features)
      if end_fields, do: stop(session, at.(s + 30), end_fields)
    end
  end

  setup do
    t0 = DateTime.add(DateTime.utc_now(), -7200) |> DateTime.truncate(:second)

    %{
      at: &DateTime.add(t0, round(&1 * 1000), :millisecond),
      filters: %{
        since: DateTime.add(t0, -60),
        until: DateTime.utc_now(),
        teams: :all,
        agent: nil,
        person: nil
      }
    }
  end

  defp classes(filters) do
    "session_turns"
    |> Rollups.all(
      filters,
      "SELECT * FROM rows WHERE interactive ORDER BY session_id, started_at"
    )
    |> Enum.group_by(& &1.session_id, &TurnClasses.classify/1)
  end

  # The classes from raw rows, then the same classes from the stored rows.
  defp assert_classes(filters, expected) do
    assert Map.take(classes(filters), Map.keys(expected)) == expected
    assert Rollups.run() > 0
    assert Map.take(classes(filters), Map.keys(expected)) == expected
  end

  test "the relay and answer rules depend on the turn before", %{at: at, filters: f} do
    turns("s1", at, [
      {0, %{}, %{}},
      {100, %{"own_length" => "1-19", "ack" => "continue"}, %{"ended_with_question" => true}},
      {200, %{"own_length" => "1-19", "ack" => "approve"}, %{}},
      {300, %{"own_length" => "1-19", "ack" => "approve"}, %{}},
      # 19 characters with no acknowledgement say too little.
      {400, %{"own_length" => "1-19"}, %{}},
      # An acknowledgement with a paste is not bare.
      {500, %{"own_length" => "1-19", "ack" => "continue", "paste_ratio" => "low"}, %{}},
      # An answer of 100 characters is an instruction.
      {600, %{}, %{"ended_with_question" => true}},
      {700, %{"own_length" => "100-499"}, nil}
    ])

    assert_classes(f, %{
      "s1" => ~w(instruct continue answer continue unclassified unclassified instruct instruct)
    })
  end

  test "plan mode and the first prompt after a plan approval are plan turns", %{
    at: at,
    filters: f
  } do
    # A short "continue" in plan mode is plan review. The person approves
    # the plan by hand in the first turn.
    turns("p1", at, [
      {0, %{"permission_mode" => "plan", "own_length" => "1-19", "ack" => "continue"}, nil}
    ])

    decision("p1", at.(10), "ExitPlanMode", "accept", "user_temporary")
    stop("p1", at.(30))

    turns("p1", at, [
      {100, %{"own_length" => "1-19", "ack" => "approve"}, %{}},
      {200, %{"own_length" => "1-19", "ack" => "approve"}, %{}}
    ])

    # The same "yes" without a permission mode (Cursor, Gemini CLI) can be
    # plan review, so it is not a Continue.
    turns("p2", at, [
      {0, %{}, %{}},
      {100, %{"own_length" => "1-19", "ack" => "approve", "permission_mode" => nil}, %{}}
    ])

    assert_classes(f, %{"p1" => ~w(plan plan continue), "p2" => ~w(instruct unclassified)})
  end

  test "a plan exit, a plan rejection and a Cursor question", %{at: at, filters: f} do
    # Claude Code leaves plan mode through exit_plan_mode in the first turn,
    # and the person rejects a plan by hand in the second turn.
    turns("m1", at, [{0, %{}, nil}])

    log("claude_code.permission_mode_changed", "m1", at.(10),
      from_mode: "plan",
      to_mode: "default",
      trigger: "exit_plan_mode"
    )

    stop("m1", at.(30))
    turns("m1", at, [{100, %{"own_length" => "1-19", "ack" => "approve"}, nil}])
    decision("m1", at.(110), "ExitPlanMode", "reject", "user_reject")
    stop("m1", at.(130))
    turns("m1", at, [{200, %{}, nil}])

    # Cursor sends the question flag on afterAgentResponse, not on stop.
    cursor = fn event, s, extra -> hook("u2", event, at.(s), extra, "cursor") end
    cursor.("beforeSubmitPrompt", 0, Map.delete(@typed, "permission_mode"))
    cursor.("afterAgentResponse", 20, %{"generation_id" => "g1", "ended_with_question" => true})
    cursor.("stop", 21, %{"generation_id" => "g1", "status" => "completed"})

    cursor.(
      "beforeSubmitPrompt",
      100,
      Map.merge(Map.delete(@typed, "permission_mode"), %{
        "own_length" => "1-19",
        "ack" => "approve"
      })
    )

    # Gemini CLI asks for a permission with a notification.
    hook("g1", "BeforeAgent", at.(0), Map.delete(@typed, "permission_mode"), "gemini_cli")
    hook("g1", "Notification", at.(5), %{"notification_type" => "ToolPermission"}, "gemini_cli")
    hook("g1", "AfterAgent", at.(20), %{"ended_with_question" => false}, "gemini_cli")

    assert [%{permission_waits: 1, end_status: "completed"}] = turn_rows(f, "g1")

    assert_classes(f, %{
      "m1" => ~w(instruct plan correction),
      "u2" => ~w(instruct answer),
      "g1" => ~w(instruct)
    })
  end

  test "a correction follows an interrupt or a rejection by hand", %{at: at, filters: f} do
    # Claude Code runs no Stop after an interrupt, so the first turn has no
    # turn end. The second turn ends with a tool failure by interrupt.
    turns("c1", at, [{0, %{}, nil}])

    turns("c1", at, [{100, %{}, nil}])
    hook("c1", "PostToolUseFailure", at.(110), %{"tool_name" => "Bash", "is_interrupt" => true})
    stop("c1", at.(130))

    # A bare "continue" after an interrupt is no correction, and no relay
    # after a completed turn. The third turn has a rejection by hand.
    turns("c1", at, [{200, %{"own_length" => "1-19", "ack" => "continue"}, nil}])
    decision("c1", at.(210), "Bash", "reject", "user_reject")
    stop("c1", at.(230))

    turns("c1", at, [
      {300, %{"own_length" => "1-19"}, nil}
    ])

    decision("c1", at.(310), "Bash", "reject", "user_reject")
    stop("c1", at.(330))

    # A marked paste after a rejection is not a correction.
    turns("c1", at, [{400, %{"paste_ratio" => "high", "paste_estimated" => false}, nil}])

    assert_classes(f, %{
      "c1" => ~w(instruct correction unclassified correction instruct)
    })
  end

  test "a stack trace paste with little own text is a failure report", %{at: at, filters: f} do
    trace = %{"structure" => ["stack_trace", "file_path"], "paste_ratio" => "high"}

    turns("f1", at, [
      {0, Map.merge(trace, %{"paste_estimated" => false}), %{}},
      {100, Map.merge(trace, %{"paste_estimated" => false, "own_length" => "100-499"}), %{}},
      # "fix it" with a trace is a failure report, and alone a retry.
      {200,
       Map.merge(trace, %{"paste_estimated" => false, "own_length" => "1-19", "ack" => "retry"}),
       %{}},
      {300, %{"own_length" => "1-19", "ack" => "retry"}, %{}},
      # 12 lines without paste markers, as the client sends them: the paste
      # is an estimate, and all characters count as own text, so the turn
      # is unknown with or without a trace.
      {400, %{"own_length" => "100-499", "paste_ratio" => "high", "structure" => ["stack_trace"]},
       %{}},
      {500, %{"own_length" => "100-499", "paste_ratio" => "high"}, nil}
    ])

    assert_classes(f, %{
      "f1" => ~w(failure_report instruct failure_report retry unclassified unclassified)
    })
  end

  test "slash commands, agent prompts and crons", %{at: at, filters: f} do
    # Claude Code sends the slash command on the OpenTelemetry prompt with
    # the ID of the hook prompt.
    for {s, name} <- [{0, "compact"}, {100, "init"}] do
      prompt("h1", at.(s), %{"own_length" => "1-19"})

      log("claude_code.user_prompt", "h1", at.(s + 0.2),
        prompt_length: 8,
        "prompt.id": "h1-#{DateTime.to_unix(at.(s))}",
        command_name: name,
        command_source: "builtin"
      )

      stop("h1", at.(s + 30))
    end

    # A hand-back of a subagent is no turn, but the turn counts it. The
    # turn ends with a cron, so the cron can start the next prompt.
    prompt("h1", at.(200))
    hook("h1", "UserPromptSubmit", at.(220), %{"prompt_id" => "h1-x", "prompt_origin" => "agent"})
    stop("h1", at.(230), %{"session_crons" => 1})
    prompt("h1", at.(300))

    # A Cursor session has no prompt IDs, so each hook prompt starts a
    # turn, also a task notification.
    hook(
      "u1",
      "beforeSubmitPrompt",
      at.(0),
      Map.merge(@typed, %{"prompt_origin" => "task"}),
      "cursor"
    )

    assert_classes(f, %{
      "h1" => ~w(housekeeping unclassified instruct agent_started),
      "u1" => ~w(agent_started)
    })

    [_, _, third, _] = turn_rows(f, "h1")
    assert third.agent_prompts == 1
  end

  test "Codex: the hook prompt joins its OpenTelemetry prompt, and Stop has no question", %{
    at: at,
    filters: f
  } do
    # The hook time has whole seconds, so the hook prompt comes 0.5 s
    # before the OpenTelemetry prompt.
    for s <- [0, 100, 200] do
      log("codex.user_prompt", "x1", at.(s + 0.5), prompt_length: 40)
    end

    codex = fn s, extra ->
      hook("x1", "UserPromptSubmit", at.(s), Map.merge(@typed, extra), "codex")
    end

    codex.(0, %{"turn_id" => "t1"})
    hook("x1", "Interrupt", at.(50), %{"turn_id" => "t1"}, "codex")
    codex.(100, %{"turn_id" => "t2"})
    hook("x1", "Stop", at.(150), %{"turn_id" => "t2", "permission_mode" => "default"}, "codex")
    codex.(200, %{"turn_id" => "t3", "own_length" => "1-19", "ack" => "approve"})

    assert_classes(f, %{"x1" => ~w(instruct correction unclassified)})
  end

  test "a hook joins the next prompt only when it leads by less than two seconds", %{
    at: at,
    filters: f
  } do
    for {session, lead} <- [{"near", 1.999}, {"boundary", 2}] do
      log("codex.user_prompt", session, at.(0), prompt_length: 40)
      hook(session, "UserPromptSubmit", at.(5), @typed, "codex")
      log("codex.user_prompt", session, at.(5 + lead), prompt_length: 40)
    end

    assert [nil, @typed["own_length"]] == Enum.map(turn_rows(f, "near"), & &1.own_length)
    assert [@typed["own_length"], nil] == Enum.map(turn_rows(f, "boundary"), & &1.own_length)
  end

  test "turns of older clients are unclassified", %{at: at, filters: f} do
    # An older hook prompt has a length, an ID and an origin, and an older
    # Stop has no question flag.
    for s <- [0, 100] do
      hook("o1", "UserPromptSubmit", at.(s), %{
        "prompt_id" => "o1-#{s}",
        "prompt_origin" => "human",
        "prompt_length" => 60
      })

      hook("o1", "Stop", at.(s + 30), %{"background_tasks" => 0})
    end

    # OpenTelemetry only: no features and no turn ends.
    for s <- [0, 100] do
      log("claude_code.user_prompt", "o2", at.(s), prompt_length: 60, "prompt.id": "o2-#{s}")
    end

    assert_classes(f, %{
      "o1" => ~w(unclassified unclassified),
      "o2" => ~w(unclassified unclassified)
    })
  end

  defp turn_rows(filters, session) do
    Rollups.all(
      "session_turns",
      filters,
      "SELECT * FROM rows WHERE session_id = $9 ORDER BY started_at",
      [session]
    )
  end

  test "a turn keeps its end, its events and the end of the turn before", %{
    at: at,
    filters: f
  } do
    prompt("e1", at.(0))
    hook("e1", "PermissionRequest", at.(5), %{"tool_name" => "Bash"})
    hook("e1", "Notification", at.(5), %{"notification_type" => "permission_prompt"})
    decision("e1", at.(6), "Bash", "accept", "user_temporary")
    stop("e1", at.(30), %{"ended_with_question" => true})
    # A notification after the turn end does not move it.
    hook("e1", "Notification", at.(90), %{"notification_type" => "idle_prompt"})
    prompt("e1", at.(130))
    # A Stop while a task runs ends no turn, and the API error explains the
    # missing turn end of the next turn: neither is an interrupt.
    stop("e1", at.(140), %{"background_tasks" => 1})
    prompt("e1", at.(200))
    log("claude_code.api_error", "e1", at.(210), status_code: "500")
    prompt("e1", at.(300))

    # Without any turn end in the session, Geared cannot infer interrupts.
    prompt("e2", at.(0))
    prompt("e2", at.(100))

    # Cursor sends an aborted status on its stop.
    hook("u1", "beforeSubmitPrompt", at.(0), @typed, "cursor")
    hook("u1", "stop", at.(20), %{"status" => "aborted"}, "cursor")

    [first, second, third, fourth] = turn_rows(f, "e1")

    assert %{
             end_status: "completed",
             ended_with_question: true,
             approvals: 1,
             permission_waits: 1,
             previous_status: nil,
             gap: nil
           } = first

    assert NaiveDateTime.compare(first.ended_at, DateTime.to_naive(at.(30))) == :eq

    assert %{
             end_status: nil,
             previous_status: "completed",
             after_question: true,
             gap: 100.0,
             own_length: "20-99",
             structure: []
           } = second

    assert %{end_status: nil, previous_status: nil} = third
    assert fourth.end_status == nil
    assert Enum.map(turn_rows(f, "e2"), & &1.end_status) == [nil, nil]
    assert [%{end_status: "interrupted"}] = turn_rows(f, "u1")
  end

  test "Claude interrupt sources override tool cancellations and terminal failures end the turn",
       %{at: at, filters: f} do
    for source <- ~w(system session user) do
      prompt(source, at.(0))
      hook(source, "PostToolUseFailure", at.(5), %{"tool_use_id" => "c", "is_interrupt" => true})
      hook(source, "Interrupt", at.(6), %{"source" => source, "reason" => "stop"})
      prompt(source, at.(12))
      log("claude_code.api_error", source, at.(15), status_code: "429")
      hook(source, "StopFailure", at.(16), %{"error" => "rate_limit"})
      prompt(source, at.(20))
      stop(source, at.(30))
    end

    for mode <- [:raw, :stored] do
      if mode == :stored, do: assert(Rollups.run() > 0)

      for source <- ~w(user system session) do
        [first, second, third] = turn_rows(f, source)

        if source == "user" do
          assert first.end_status == "interrupted"
          assert first.interrupts == 1
          assert NaiveDateTime.compare(first.last_action, DateTime.to_naive(at.(6))) == :eq
        else
          assert first.end_status == "stopped"
          assert first.interrupts == 0
          assert first.last_action == first.started_at
        end

        assert second.end_status == "failed"
        assert NaiveDateTime.compare(second.ended_at, DateTime.to_naive(at.(16))) == :eq
        assert third.previous_status == "failed"
      end
    end
  end
end
