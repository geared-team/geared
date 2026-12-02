defmodule Geared.Analytics.SessionAnatomyTest do
  # The test runs the rollup job, so it does not run at the same time as
  # other job tests.
  use Geared.DataCase, async: false

  alias Geared.{Ingest, Rollups}
  alias Geared.Analytics.{SessionAnatomy, Timing}

  @sha "a07bb86e93222e276ea5f7b40607a5ed925b2f96"

  setup do
    t0 = DateTime.add(DateTime.utc_now(), -4 * 3600) |> DateTime.truncate(:second)
    %{at: &DateTime.add(t0, round(&1 * 60))}
  end

  # A hook event as the client sends it (`keep` in src/lib.rs of geared-team/geared-cli).
  defp hook(at, event, extra) do
    Ingest.hook(
      Map.merge(
        %{"session_id" => "s1", "hook_event_name" => event, "user_email" => "ana@acme.com"},
        extra
      ),
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(at, :millisecond)}",
        "x-geared-team" => "platform",
        "x-geared-repo" => "git@github.com:acme/api.git",
        "x-geared-head" => @sha
      }
    )
  end

  defp log(at, name, attrs), do: log_as("s1", at, name, attrs)

  defp log_as(session, at, name, attrs) do
    attr = &%{"key" => "#{&1}", "value" => %{"stringValue" => "#{&2}"}}
    key = if String.starts_with?(name, "codex"), do: "conversation.id", else: "session.id"

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr.("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => name},
                  "attributes" =>
                    [attr.(key, session), attr.("user.email", "ana@acme.com")] ++
                      Enum.map(attrs, fn {k, v} -> attr.(k, v) end)
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp prompt(at, n, features \\ %{}) do
    hook(
      at,
      "UserPromptSubmit",
      Map.merge(
        %{
          "prompt_id" => "p#{n}",
          "prompt_origin" => "human",
          "prompt_length" => 60,
          "permission_mode" => "default",
          "own_length" => "20-99",
          "paste_ratio" => "none",
          "paste_estimated" => false,
          "structure" => [],
          "ack" => "none"
        },
        features
      )
    )
  end

  defp stop(at) do
    hook(at, "Stop", %{
      "permission_mode" => "default",
      "background_tasks" => 0,
      "session_crons" => 0,
      "ended_with_question" => false
    })
  end

  defp lane(anatomy, key), do: Enum.find(anatomy.lanes, &(&1.key == key))
  defp seconds(items), do: Enum.sum_by(items, &DateTime.diff(&1.f, &1.s, :millisecond)) / 1000

  test "the lanes cover the session, and the Human time lane is the union of the human lanes", %{
    at: at
  } do
    # Turn 1 (0 to 10) with a tool call and a decision by hand, and its
    # lead-in from -15 (steering). Then a continue after 3 minutes of
    # review, with its lead-in from -2 (relaying).
    prompt(at.(0), 1)
    # A call that ends 30 s after the first row and ran for 60 s starts before it.
    log(at.(0.5), "claude_code.tool_result",
      tool_name: "Read",
      success: true,
      duration_ms: 60_000
    )

    log(at.(4), "claude_code.tool_result", tool_name: "Bash", success: true, duration_ms: 30_000)

    log(at.(5), "claude_code.tool_decision",
      tool_name: "Bash",
      decision: "accept",
      source: "user_temporary",
      tool_use_id: "d1"
    )

    stop(at.(10))
    prompt(at.(13), 2, %{"ack" => "continue", "own_length" => "1-19"})

    # Turn 2 (13 to 50) with no human action: Agent running stops at 28,
    # and 28 to 50 is the upper bound. A subagent and a commit run inside.
    hook(at.(15), "SubagentStart", %{"agent_id" => "a1", "agent_type" => "Explore"})
    hook(at.(20), "SubagentStop", %{"agent_id" => "a1", "agent_type" => "Explore"})

    hook(at.(40), "PostToolUse", %{
      "tool_use_id" => "c1",
      "tool_name" => "Bash",
      "commit_sha" => "a07bb86"
    })

    stop(at.(50))

    # A typed instruction after 5 minutes, with its lead-in from 40
    # (steering), a short turn, the pull request, and the session end 4
    # minutes later, with its close from 47 (other).
    prompt(at.(55), 3)

    hook(at.(57), "PostToolUse", %{
      "tool_use_id" => "pr1",
      "tool_name" => "Bash",
      "pr_urls" => ["https://github.com/acme/api/pull/7"]
    })

    stop(at.(58))
    hook(at.(62), "SessionEnd", %{})

    # A Codex thread of the session ends after its last row.
    Ingest.hook(
      %{"session_id" => "s1", "hook_event_name" => "SubagentStart", "agent_id" => "thread-1"},
      %{
        "x-geared-agent" => "codex",
        "x-geared-time" => "#{DateTime.to_unix(at.(56), :millisecond)}"
      }
    )

    log_as("thread-1", at.(64), "codex.tool_result", tool_name: "exec_command", success: true)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/7",
      repo: "acme/api",
      number: 7,
      state: "merged",
      opened_at: DateTime.truncate(at.(57), :second),
      merged_at: DateTime.add(DateTime.truncate(at.(62), :second), 3600),
      synced_at: DateTime.utc_now(:second)
    })

    filters = %{since: at.(-30), until: DateTime.utc_now(), teams: :all, person: nil, agent: nil}

    for run <- [:raw, :stored] do
      if run == :stored, do: Rollups.run()
      a = SessionAnatomy.build("s1")

      # The span runs from the first lead-in to the end of the last segment,
      # and every mark is inside it.
      assert DateTime.compare(a.start, at.(-15)) == :eq
      assert DateTime.compare(a.finish, at.(64)) == :eq

      for l <- a.lanes, i <- l.items do
        assert DateTime.compare(i.s, a.start) != :lt and DateTime.compare(i.f, a.finish) != :gt,
               "#{l.key}: #{inspect(i)}"
      end

      # The human lanes overlap. Their union, -15 to 28 and 40 to 62, is
      # the human time of the session.
      human = lane(a, "human").items
      assert length(human) == 2
      assert seconds(human) == (43 + 22) * 60
      assert_in_delta seconds(human), Timing.human_seconds(filters).total, 1.0e-6

      assert seconds(lane(a, "relaying").items) == 900
      assert seconds(lane(a, "steering").items) == 900 + 900
      assert seconds(lane(a, "other").items) == 900
      assert seconds(lane(a, "running").items) == (10 + 15 + 3) * 60
      assert seconds(lane(a, "uncapped").items) == 22 * 60

      assert [%{title: "Bash approved by hand"}] = lane(a, "approvals").items

      assert [%{title: "Explore a1"}, %{title: "subagent thread-1", s: s2, f: f2}] =
               lane(a, "subagents").items

      assert {DateTime.compare(s2, at.(56)), DateTime.compare(f2, at.(64))} == {:eq, :eq}

      assert [%{s: s, f: f, title: "Bash, 30.0 s"}] = lane(a, "tool:Bash").items
      assert DateTime.diff(f, s) == 30
      assert [%{title: "Commit a07bb86 in acme/api"}] = lane(a, "commits").items
      assert [%{title: "acme/api#7 opened"}] = lane(a, "pull_requests").items
      assert [%{title: "acme/api#7 merged"}] = a.later
    end
  end
end
