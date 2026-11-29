defmodule GearedWeb.ConfigGroupsLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.Analytics.Configs

  defp start(id, hash) do
    at = DateTime.add(DateTime.utc_now(), -86_400)

    Geared.Ingest.hook(
      %{
        "session_id" => id,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{"CLAUDE.md" => hash}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-team" => "design",
        "x-geared-time" => "#{DateTime.to_unix(at)}"
      }
    )
  end

  setup do
    start("g1", "aaaaaaaaaaaaaaaa")
    start("g2", "bbbbbbbbbbbbbbbb")
    until = DateTime.utc_now()
    filters = %{since: DateTime.add(until, -30 * 86_400), until: until, teams: :all}
    %{fps: filters |> Configs.configs() |> Enum.map(& &1.fingerprint) |> Enum.sort()}
  end

  test "an admin names selected configurations, and the group shows with low confidence",
       %{fps: [fp_a, fp_b]} do
    conn = log_in_user(build_conn(), user_fixture(role: "admin"))
    {:ok, view, _} = live(conn, ~p"/configs")

    view |> element("#select-#{fp_a}") |> render_click()
    view |> element("#select-#{fp_b}") |> render_click()
    view |> form("#group-form", group: %{name: "with the security MCP"}) |> render_submit()

    assert has_element?(view, "#config-groups-table td", "with the security MCP")
    assert has_element?(view, "#config-groups-table td", "Low confidence: 2 sessions")

    {:ok, sessions, _} = live(conn, ~p"/sessions?config_group=with the security MCP")
    assert has_element?(sessions, "#session-g1")
    assert has_element?(sessions, "#session-g2")

    # A second group with the same name fails.
    view |> element("#select-#{fp_a}") |> render_click()
    view |> form("#group-form", group: %{name: "with the security MCP"}) |> render_submit()
    assert has_element?(view, "#group-form", "a group has this name")
  end

  test "a lead sees the groups, and the page refuses to save a group for a lead",
       %{fps: [fp_a, _]} do
    {:ok, _} = Configs.create_group(%{name: "baseline", fingerprints: [fp_a]})

    lead = user_fixture(role: "lead", teams: ["design"])
    {:ok, view, _} = live(log_in_user(build_conn(), lead), ~p"/configs")

    assert has_element?(view, "#config-groups-table td", "baseline")
    assert has_element?(view, "#config-groups-table td", "In no group")
    refute has_element?(view, "#group-form")

    render_hook(view, "save_group", %{"group" => %{"name" => "forged"}})
    assert Enum.map(Configs.list_groups(), & &1.name) == ["baseline"]
  end
end
