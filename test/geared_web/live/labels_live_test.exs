defmodule GearedWeb.LabelsLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  defp turn(session, who) do
    at = DateTime.add(DateTime.utc_now(), -3600)

    Geared.Ingest.hook(
      %{
        "session_id" => session,
        "hook_event_name" => "UserPromptSubmit",
        "user_email" => who,
        "prompt_id" => "#{session}-1",
        "prompt_origin" => "human",
        "permission_mode" => "default",
        "own_length" => "20-99",
        "paste_ratio" => "none",
        "paste_estimated" => false,
        "structure" => [],
        "ack" => "none"
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  test "a person labels their own turn and sees the class of the rules after", %{conn: conn} do
    user = Geared.AccountsFixtures.user_fixture()
    turn("mine", user.email)
    turn("theirs", "bo@acme.com")
    [theirs] = Geared.Analytics.TurnLabels.recent("bo@acme.com")

    {:ok, view, _html} = live(log_in_user(conn, user), ~p"/labels")
    refute has_element?(view, "#turn-0-result")
    refute render(view) =~ "Rules:"

    # A forged event for the turn of another person changes nothing.
    render_submit(view, "label", %{
      "turn" => "theirs|#{theirs.started_at}",
      "label" => "plan"
    })

    assert render(view) =~ "only your own recent turns"
    assert Geared.Repo.query!("SELECT count(*) FROM turn_labels").rows == [[0]]

    view |> form("#turn-0-form", %{"label" => "plan"}) |> render_submit()
    assert has_element?(view, "#turn-0-result", "Rules: Instruction")
    assert has_element?(view, "#turn-0-result", "Different")

    view |> element("#delete-labels") |> render_click()
    assert has_element?(view, "#turn-0-form")
  end
end
