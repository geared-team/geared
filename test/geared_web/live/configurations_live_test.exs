defmodule GearedWeb.ConfigurationsLiveTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest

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
end
