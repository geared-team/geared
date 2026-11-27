defmodule Geared.Analytics.AttentionFlowTest do
  # The minimum group is application config, and the tests run the rollup
  # job, so they do not run at the same time as others.
  use Geared.DataCase, async: false

  import Geared.SankeyAssertions

  alias Geared.{Ingest, Rollups}
  alias Geared.Analytics.{AttentionFlow, Timing}

  @sha "b07bb86e0c7a1d2e3f4a5b6c7d8e9f0a1b2c3d4e"

  setup do
    min_group_turns(1)
    t0 = DateTime.add(DateTime.utc_now(), -7200) |> DateTime.truncate(:second)

    %{
      at: &DateTime.add(t0, &1 * 60),
      filters: %{
        since: DateTime.add(t0, -60),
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

  defp minutes(hours), do: hours * 60

  test "steering beats agent running in parallel sessions, and no hour counts twice", %{
    at: at,
    filters: f
  } do
    # Session a: one long turn from minute 0 to 30, no commit.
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

    # 0 to 5: a watches. 5 to 6: both watch, half each. 6 to 10: b steers,
    # and a still runs. 10 to 12: both watch. 12 to 30: a watches.
    for run <- [:raw, :stored] do
      if run == :stored, do: assert(Rollups.run() > 0)

      %{withheld: nil, chart: chart, bands: bands} = AttentionFlow.flow(f)
      assert_conserved(chart)

      assert_in_delta chart.total * 3600, Timing.human_seconds(f).total, 1.0e-6
      assert_in_delta minutes(chart.total), 30.0, 1.0e-6

      activity = column(chart, 1)
      assert Map.keys(activity) |> Enum.sort() == ["running", "steering"]
      assert_in_delta minutes(activity["steering"]), 4.0, 1.0e-6
      assert_in_delta minutes(activity["running"]), 26.0, 1.0e-6

      # b owns 0.5 + 4 + 1 minutes, a owns the rest.
      sessions = column(chart, 2)
      assert_in_delta minutes(sessions["delivered"]), 5.5, 1.0e-6
      assert_in_delta minutes(sessions["none"]), 24.5, 1.0e-6

      # The hours of b split evenly across its two deliveries.
      outcome = column(chart, 3)
      assert_in_delta minutes(outcome["escaped"]), 2.75, 1.0e-6
      assert_in_delta minutes(outcome["clean"]), 2.75, 1.0e-6

      # b has two steering turns and no relay turn.
      assert [%{band: "low", withheld: nil, deliveries: 2, escape: 0.5}] = bands
    end

    # 3 turns show the flow, but the band of b has only 2 turns.
    min_group_turns(3)

    assert %{withheld: nil, bands: [%{band: "low", withheld: :turns} = band]} =
             AttentionFlow.flow(f)

    assert {band.deliveries, band.escape} == {nil, nil}
  end

  test "a tie at the top splits evenly, and a wait before a relay prompt is relaying" do
    turn = fn s, e, h, next -> %{s: s, e: e, h: h, next: next} end

    seconds =
      AttentionFlow.sweep([
        # x: a turn from 0 to 100, then a wait to 160 before a relay prompt.
        %{sid: "x", who: "p", turns: [turn.(0, 100, 160, "relay")]},
        # y: a turn from 50 to 100, then a wait to 160 before a relay prompt.
        %{sid: "y", who: "p", turns: [turn.(50, 100, 160, "relay")]},
        # z: another person at the same time counts on their own.
        %{sid: "z", who: "q", turns: [turn.(0, 160, 160, nil)]}
      ])

    assert seconds == %{
             {1, "x"} => 75.0,
             {1, "y"} => 25.0,
             {3, "x"} => 30.0,
             {3, "y"} => 30.0,
             {1, "z"} => 160.0
           }
  end

  test "the minimum group withholds the flow", %{at: at, filters: f} do
    prompt("a", at.(0), "ana@acme.com")
    stop("a", at.(30), "ana@acme.com")

    min_group_size(2)
    assert AttentionFlow.flow(f) == %{withheld: :people}

    min_group_size(1)
    min_group_turns(2)
    assert AttentionFlow.flow(f) == %{withheld: :turns}
  end
end
