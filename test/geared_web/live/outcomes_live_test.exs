defmodule GearedWeb.OutcomesLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  alias Geared.Activity
  alias Geared.Activity.Event

  test "shows a linked pull request that has no GitHub data yet", %{conn: conn} do
    Activity.insert(Event, [
      %{
        source: "import",
        source_key: "pr:test",
        agent: "codex",
        name: "test",
        kind: "pull_request",
        session_id: "s1",
        time: DateTime.utc_now(),
        data: %{
          "url" => "https://github.com/acme/api/pull/3",
          "repo" => "acme/api",
          "number" => 3
        },
        attributes: %{}
      }
    ])

    {:ok, view, _html} = live(conn, ~p"/outcomes")

    assert has_element?(view, "#pull-requests", "acme/api#3")
    assert has_element?(view, "#pull-requests", "not synced")
    assert has_element?(view, "#stat-merge-rate", "–")
  end
end
