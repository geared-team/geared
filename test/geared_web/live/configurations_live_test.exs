defmodule GearedWeb.ConfigurationsLiveTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.Analytics.Configs

  # A session start of ana `days` ago with the CLAUDE.md `hash` and the
  # user MCP servers `servers`.
  defp config(days, hash, servers) do
    Geared.Ingest.hook(
      %{
        "session_id" => "c#{days}",
        "hook_event_name" => "SessionStart",
        "user_email" => "ana@acme.dev",
        "geared_config" => %{
          "CLAUDE.md" => hash,
          "skills" => [%{"name" => "review", "scope" => "project"}],
          "mcp_servers" => Enum.map(servers, &%{"name" => &1, "scope" => "user"}),
          "plugins" => [],
          "rules" => %{"allow" => 4, "deny" => 1}
        }
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "github.com/acme/api",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -days * 86_400))}"
      }
    )
  end

  defp ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#configs-table tbody tr")
    |> Enum.map(&(&1 |> LazyHTML.attribute("id") |> hd() |> String.trim_leading("config-")))
  end

  test "each configuration shows what it holds and what changed from the one before", %{
    conn: conn
  } do
    config(3, "aaaaaaaaaaaaaaaa", ["github"])
    config(1, "bbbbbbbbbbbbbbbb", ["github", "sentry"])

    {:ok, practices, _} = live(conn, ~p"/practices")
    assert has_element?(practices, ~s(#configurations-link[href^="/practices/configurations"]))

    {:ok, view, _} = live(conn, ~p"/practices/configurations")
    # The newest configuration comes first.
    [new, old] = ids(view)

    assert has_element?(view, "#answer-text", "2 configurations started sessions")
    assert has_element?(view, "#answer-text", "1 of them changed")
    assert has_element?(view, "#config-#{new}-contents", "MCP servers: github, sentry")
    assert has_element?(view, "#config-#{new}-contents", "Skills: review")
    assert has_element?(view, "#config-#{new}-contents", "Rules: 4 allow, 1 deny")

    assert has_element?(
             view,
             "#config-#{new}-change",
             "ana@acme.dev: CLAUDE.md changed, MCP server sentry added"
           )

    assert has_element?(view, "#config-#{old}-change", "No earlier configuration")

    csv = get(conn, ~p"/export/configs").resp_body
    assert csv =~ "MCP servers"
    assert csv =~ "github, sentry"
  end

  test "the list has the configurations of the selected range, 90 days by default", %{conn: conn} do
    config(10, "aaaaaaaaaaaaaaaa", [])
    config(0, "bbbbbbbbbbbbbbbb", [])

    {:ok, view, _} = live(conn, ~p"/practices/configurations")
    assert length(ids(view)) == 2

    {:ok, view, _} = live(conn, ~p"/practices/configurations?range=7d")
    assert length(ids(view)) == 1
  end

  test "an empty list names the missing configuration and links the health page", %{conn: conn} do
    Geared.Ingest.hook(
      %{"session_id" => "s", "hook_event_name" => "Stop", "user_email" => "nora@example.com"},
      %{"x-geared-agent" => "claude_code"}
    )

    {:ok, view, _} = live(conn, ~p"/practices/configurations")
    render_async(view)
    assert has_element?(view, "#configs-gap", "Configuration: missing for 1 of 1 people.")
    assert has_element?(view, ~s(#configs-gap a[href="/data-health"]))
  end

  test "an admin names selected configurations, and the group joins the comparisons" do
    config(2, "aaaaaaaaaaaaaaaa", [])
    config(1, "bbbbbbbbbbbbbbbb", [])
    conn = log_in_user(build_conn(), user_fixture(role: "admin"))
    {:ok, view, _} = live(conn, ~p"/practices/configurations")
    [fp_a, fp_b] = ids(view)

    view |> element("#select-#{fp_a}") |> render_click()
    view |> element("#select-#{fp_b}") |> render_click()
    view |> form("#group-form", group: %{name: "with the security MCP"}) |> render_submit()

    [group] = Configs.list_groups()
    assert has_element?(view, "#group-names", "with the security MCP")

    {:ok, practices, _} = live(conn, ~p"/practices")
    assert has_element?(practices, "#practice-group-#{group.id}", "with the security MCP")
    assert has_element?(practices, "#difference-group-#{group.id}")

    {:ok, sessions, _} = live(conn, ~p"/sessions?config_group=with the security MCP")
    assert has_element?(sessions, "#session-c2")
    assert has_element?(sessions, "#session-c1")

    # A second group with the same name fails.
    view |> element("#select-#{fp_a}") |> render_click()
    view |> form("#group-form", group: %{name: "with the security MCP"}) |> render_submit()
    assert has_element?(view, "#group-form", "a group has this name")

    practices |> element("#delete-group-#{group.id}") |> render_click()
    assert Configs.list_groups() == []
  end

  test "a lead sees the groups, and the page refuses to save a group for a lead" do
    config(1, "aaaaaaaaaaaaaaaa", [])
    until = DateTime.utc_now()
    filters = %{since: DateTime.add(until, -30 * 86_400), until: until, teams: :all}
    [%{fingerprint: fp}] = Configs.configs(filters)
    {:ok, group} = Configs.create_group(%{name: "baseline", fingerprints: [fp]})

    conn = log_in_user(build_conn(), user_fixture(role: "lead"))
    {:ok, view, _} = live(conn, ~p"/practices/configurations")

    assert has_element?(view, "#group-names", "baseline")
    refute has_element?(view, "#group-form")
    refute has_element?(view, "#select-#{fp}")

    render_hook(view, "toggle", %{"fingerprint" => fp})
    render_hook(view, "save_group", %{"group" => %{"name" => "forged"}})
    assert Enum.map(Configs.list_groups(), & &1.name) == ["baseline"]

    {:ok, practices, _} = live(conn, ~p"/practices")
    refute has_element?(practices, "[id^='delete-group-']")
    render_hook(practices, "delete_group", %{"id" => group.id})
    assert Enum.map(Configs.list_groups(), & &1.name) == ["baseline"]
  end
end
