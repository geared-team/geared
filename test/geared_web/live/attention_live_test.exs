defmodule GearedWeb.AttentionLiveTest do
  # The minimum of turns is application config, so these tests do not run
  # at the same time as others.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup do
    at = DateTime.add(DateTime.utc_now(), -3600)

    for {event, offset, extra} <- [
          {"UserPromptSubmit", 0,
           %{
             "prompt_id" => "a-1",
             "prompt_origin" => "human",
             "permission_mode" => "default",
             "own_length" => "20-99",
             "paste_ratio" => "none",
             "paste_estimated" => false,
             "structure" => [],
             "ack" => "none"
           }},
          {"Stop", 600, %{"background_tasks" => 0, "ended_with_question" => false}}
        ] do
      Geared.Ingest.hook(
        Map.merge(
          %{"session_id" => "a", "hook_event_name" => event, "user_email" => "ana@acme.com"},
          extra
        ),
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(at) + offset}",
          "x-geared-team" => "platform"
        }
      )
    end

    :ok
  end

  test "the attention page draws the flow of one turn with the low confidence label", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/attention")
    assert has_element?(view, "#attention-total", "0.2 h")
    assert has_element?(view, "#attention-low-confidence", "Low confidence: 1 turn")
    assert has_element?(view, "#attention-sankey-table", "Agent running")
    assert has_element?(view, "#attention-band")
    assert has_element?(view, "#attention-uncapped")
    assert has_element?(view, "#relay-slip", "No delivered sessions")

    Geared.DataCase.min_turns(1)
    {:ok, view, _html} = live(conn, ~p"/attention")
    refute has_element?(view, "#attention-low-confidence")
  end

  test "the answer gives the human time, and a member sees no supervision row", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/attention")

    assert has_element?(
             view,
             "#answer-text",
             "People spent 0.2 h with agents in the last 30 days."
           )

    assert has_element?(view, "#supervision-table a", "ana@acme.com")
    assert has_element?(view, "#turn-classes-none")
    assert conn |> get("/export/supervision") |> response(200) =~ "ana@acme.com,platform"

    member = Geared.AccountsFixtures.user_fixture(email: "bo@acme.com", role: "member")
    {:ok, view, _html} = live(log_in_user(build_conn(), member), ~p"/attention")
    assert has_element?(view, "#answer-text", "0.2 h")
    refute has_element?(view, "#supervision")
    refute render(view) =~ "ana@acme.com"
    assert log_in_user(build_conn(), member) |> get("/export/supervision") |> response(403)
  end

  test "the active time and the calendar of the telemetry show on the attention page", %{
    conn: conn
  } do
    Geared.Ingest.ingest("logs", Geared.Fixtures.otlp("claude_logs"))

    {:ok, view, _html} = live(conn, ~p"/attention?range=all")
    render_async(view)
    assert has_element?(view, "#active-time", "Keyboard")
    assert has_element?(view, "#calendar-agent svg")
    assert has_element?(view, "#calendar-human svg")
    assert has_element?(view, "#calendar-off-hours", "Overnight and weekend agent time")
  end

  test "the turn classes of a team with 50 turns show as shares", %{conn: conn} do
    at = DateTime.add(DateTime.utc_now(), -3600)

    for p <- 1..5, i <- 1..10 do
      Geared.Ingest.hook(
        %{
          "session_id" => "big-#{p}",
          "hook_event_name" => "UserPromptSubmit",
          "prompt_id" => "big-#{p}-#{i}",
          "prompt_origin" => "human",
          "user_email" => "p#{p}@acme.dev",
          "own_length" => if(i == 1, do: "1-19", else: "20-99"),
          "paste_ratio" => "none",
          "ack" => "none"
        },
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(DateTime.add(at, i * 60))}",
          "x-geared-team" => "big"
        }
      )
    end

    Geared.AccountsFixtures.team_fixture("big")

    {:ok, view, _} = live(conn, ~p"/attention")

    # The first turn of each person says too little, so 5 of 50 turns are
    # unclassified.
    assert has_element?(view, "#turn-classes-big", "90.0%")
    assert has_element?(view, "#turn-classes-big", "10.0%")
    assert has_element?(view, "#turn-classes-big", "50")
  end

  test "a relay band with fewer turns than the minimum shows its values with the label", %{
    conn: conn
  } do
    url = "https://github.com/acme/api/pull/1"
    now = DateTime.utc_now(:second)

    Geared.Ingest.hook(
      %{
        "session_id" => "a",
        "tool_use_id" => "t-1",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    Geared.Fixtures.pull_request!(%{
      url: url,
      repo: "acme/api",
      number: 1,
      state: "merged",
      opened_at: DateTime.add(now, -1800),
      merged_at: now,
      closed_at: now,
      synced_at: now
    })

    {:ok, view, _html} = live(conn, ~p"/attention")
    assert has_element?(view, "#band-low", "0%")
    assert has_element?(view, "#band-low-low-confidence", "Low confidence: 1 turn")
  end
end
