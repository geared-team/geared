defmodule GearedWeb.AttentionLiveTest do
  # The minimum of turns is application config, so these tests do not run
  # at the same time as others.
  use GearedWeb.ConnCase, async: false

  @moduletag :pull_requests

  import Phoenix.LiveViewTest

  setup do
    Geared.Fixtures.lock_pull_requests()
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
