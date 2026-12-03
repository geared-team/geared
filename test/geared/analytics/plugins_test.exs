defmodule Geared.Analytics.PluginsTest do
  use Geared.DataCase, async: true

  alias Geared.Analytics.Plugins
  alias Geared.Ingest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  defp headers(at) do
    %{
      "x-geared-agent" => "claude_code",
      "x-geared-team" => "web",
      "x-geared-time" => "#{DateTime.to_unix(at)}"
    }
  end

  # A Claude Code session start of `email` with the plugin keys `plugins`
  # and the plugin skills `skills`.
  defp start(id, email, at, plugins, skills) do
    Ingest.hook(
      %{
        "session_id" => id,
        "user_email" => email,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "plugins" => plugins,
          "skills" => Enum.map(skills, &%{"name" => &1, "scope" => "plugin"})
        }
      },
      headers(at)
    )
  end

  defp skill_run(id, email, at, skill) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, 10), :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.skill_activated"},
                  "attributes" => [
                    attr("session.id", id),
                    attr("user.email", email),
                    attr("skill.name", skill)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp command(id, email, at, name) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, 5), :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => [
                    attr("session.id", id),
                    attr("user.email", email),
                    attr("prompt_length", 7),
                    attr("command_name", name),
                    attr("command_source", "custom")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp tool_call(id, email, at, tool) do
    Ingest.hook(
      %{
        "session_id" => id,
        "user_email" => email,
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "#{id}-#{tool}",
        "tool_name" => tool,
        "tool_result_bytes" => 500
      },
      headers(DateTime.add(at, 20))
    )
  end

  defp filters do
    until = DateTime.utc_now()
    %{since: DateTime.add(until, -30 * 86_400), until: until, teams: :all}
  end

  test "a plugin is used when its skill runs or a tool of its MCP server is called" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # Ana runs a skill of kit. Bo calls a tool of the MCP server of the
    # linear plugin. Nobody runs the skill of docs. hooky has only hooks,
    # so no list names a skill or a server of it.
    start("a1", "ana@acme.com", at, ["kit@market", "linear@official", "hooky@market"], [
      "kit:review"
    ])

    skill_run("a1", "ana@acme.com", at, "kit:review")
    start("b1", "bo@acme.com", at, ["linear@official", "docs@market"], ["docs:write"])
    tool_call("b1", "bo@acme.com", at, "mcp__plugin_linear_linear__list_issues")

    %{rows: rows, reporting: reporting} = Plugins.page(filters())
    plugins = Map.new(rows, &{&1.name, &1})

    assert reporting == 2
    assert %{installed: 1, used: 1, seen: true, last_used: %DateTime{}} = plugins["kit@market"]
    assert %{installed: 2, used: 1, seen: true} = plugins["linear@official"]
    assert %{installed: 1, used: 0, seen: true, last_used: nil} = plugins["docs@market"]
    assert %{installed: 1, used: 0, seen: false} = plugins["hooky@market"]

    assert Enum.filter(rows, &Plugins.unused?/1) |> Enum.map(& &1.name) == ["docs@market"]

    # The Trim finding names the unused plugin next to its unused skill,
    # and hooky, which Geared cannot see used, stays out.
    assert %{title: "Installed, but not used: 1 installed skill and 1 plugin", detail: detail} =
             Geared.Analytics.Trim.unused_toolset(filters())

    assert detail =~ "1 installed skill and 1 plugin ran 0 times."
  end

  test "the longest plugin name owns a skill and a server" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    start("c1", "cy@acme.com", at, ["kit@market", "kit-pro@market"], ["kit-pro:lint"])
    skill_run("c1", "cy@acme.com", at, "kit-pro:lint")
    tool_call("c1", "cy@acme.com", at, "mcp__plugin_kit-pro_server__run")

    plugins = Map.new(Plugins.page(filters()).rows, &{&1.name, &1})

    assert %{used: 1} = plugins["kit-pro@market"]
    assert %{used: 0} = plugins["kit@market"]
  end

  test "a slash command counts for a plugin only when a skill list has its name" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # kit:review is a skill of kit. kit:notes is a command of a project
    # folder named kit, so no list names it.
    start("d1", "di@acme.com", at, ["kit@market"], ["kit:review"])
    command("d1", "di@acme.com", at, "kit:notes")
    start("e1", "ed@acme.com", at, ["kit@market"], ["kit:review"])
    command("e1", "ed@acme.com", at, "kit:review")

    assert [%{name: "kit@market", installed: 2, used: 1}] = Plugins.page(filters()).rows
  end
end
