defmodule Geared.Annotations.ReachTest do
  use Geared.DataCase, async: true

  alias Geared.Annotations.{Annotation, Reach}
  alias Geared.Ingest

  # The hook keeps a time only within 30 days, so the times follow the clock.
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session of `email` in the team web, with a prompt and
  # a request to `model`, and the signals in `opts`:
  #
  # - `skill: name`: a `skill_activated` event.
  # - `decision: {command, source}`: a Bash decision on `command`, by
  #   `source` (`config` is a rule, `user_temporary` a person).
  # - `config: true`: a session start with a CLAUDE.md hash.
  defp session(id, email, at, model, opts \\ []) do
    common = [attr("session.id", id), attr("user.email", email)]

    record =
      &%{
        "timeUnixNano" => nanos(&2),
        "body" => %{"stringValue" => &1},
        "attributes" => common ++ &3
      }

    extra =
      Enum.flat_map(opts, fn
        {:skill, name} ->
          [
            record.("claude_code.skill_activated", DateTime.add(at, 20), [
              attr("skill.name", name)
            ])
          ]

        {:decision, {command, source}} ->
          [
            record.("claude_code.tool_decision", DateTime.add(at, 30), [
              attr("tool_name", "Bash"),
              attr("decision", "accept"),
              attr("source", source),
              attr("tool_use_id", "#{id}-t"),
              attr("tool_parameters", Jason.encode!(%{"full_command" => command}))
            ])
          ]

        {:config, true} ->
          []
      end)

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [
            %{
              "logRecords" =>
                [
                  record.("claude_code.user_prompt", at, [attr("prompt_length", "40")]),
                  record.("claude_code.api_request", DateTime.add(at, 10), [
                    attr("request_id", "r-#{id}"),
                    attr("model", model),
                    attr("cost_usd", "1.0")
                  ])
                ] ++ extra
            }
          ]
        }
      ]
    })

    if opts[:config] do
      Ingest.hook(
        %{
          "session_id" => id,
          "hook_event_name" => "SessionStart",
          "geared_config" => %{"CLAUDE.md" => "0123456789abcdef"}
        },
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(at, :millisecond)}"
        }
      )
    end
  end

  defp filters(teams \\ :all),
    do: %{since: DateTime.add(now(), -7 * 86_400), until: now(), teams: teams}

  defp reach(kind, name, command \\ nil) do
    annotation = %Annotation{rollout_kind: kind, rollout_name: name, rollout_command: command}
    Reach.window(annotation, filters(), ["ana@acme.com", "bo@acme.com", "cy@acme.com"])
  end

  setup do
    at = DateTime.add(now(), -2 * 86_400)

    session("s-ana", "ana@acme.com", at, "claude-sonnet-5-5",
      skill: "review",
      decision: {"mix test --stale", "config"},
      config: true
    )

    session("s-bo", "bo@acme.com", at, "claude-opus-5-5",
      decision: {"mix test", "user_temporary"}
    )

    session("s-cy", "cy@acme.com", at, "claude-opus-5-5")
    :ok
  end

  test "a skill reaches the people with a run of it" do
    assert reach("skill", "review") == %{users: 1, active: 3}
    assert reach("skill", "deploy") == %{users: 0, active: 3}
  end

  test "a model reaches the people with a request to it" do
    assert reach("model", "claude-opus-5-5") == %{users: 2, active: 3}
  end

  test "a rule reaches only the people whose decisions a rule made" do
    assert reach("rule", "Bash", "mix test") == %{users: 1, active: 3}
    assert reach("rule", "Bash", "git status") == %{users: 0, active: 3}
    # A rule for all commands of the tool.
    assert reach("rule", "Bash") == %{users: 1, active: 3}
  end

  test "a configuration reaches the people whose sessions started with it" do
    assert %{config: [{fingerprint, ["CLAUDE.md"]}]} = Reach.known(filters())
    assert reach("config", fingerprint) == %{users: 1, active: 3}
  end

  test "only active people count as users" do
    annotation = %Annotation{rollout_kind: "model", rollout_name: "claude-opus-5-5"}
    assert Reach.window(annotation, filters(), ["bo@acme.com"]) == %{users: 1, active: 1}
  end

  test "a change that rolls out nothing has no reach" do
    assert Reach.window(%Annotation{}, filters(), ["ana@acme.com"]) == nil
  end

  test "the known values come from the data, the most used first, in the teams of the viewer" do
    known = Reach.known(filters())

    assert known.skill == ["review"]
    assert known.model == ["claude-opus-5-5", "claude-sonnet-5-5"]
    assert {"Bash", "mix test"} in known.rule

    assert known.person == ["ana@acme.com", "bo@acme.com", "cy@acme.com"]

    assert Reach.known(filters(["api"])) ==
             %{skill: [], model: [], rule: [], config: [], person: []}
  end

  describe "gate/1" do
    defp after_window(users, active), do: %{before: nil, after: %{users: users, active: active}}

    test "opens at exactly 50% of the active people and waits below" do
      assert Reach.gate(after_window(1, 2)) == :open
      assert Reach.gate(after_window(10, 20)) == :open
      assert Reach.gate(after_window(9, 19)) == :waits
      assert Reach.gate(after_window(6, 21)) == :waits
    end

    test "waits without active people, and is unknown without a reach" do
      assert Reach.gate(after_window(0, 0)) == :waits
      assert Reach.gate(nil) == :unknown
    end
  end
end
