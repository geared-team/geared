defmodule Geared.Analytics.ConfigsTest do
  use Geared.DataCase, async: true

  alias Geared.Analytics.Configs
  alias Geared.Ingest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  # A session of `email` that starts `days` ago in `repo` with `config`.
  defp start(id, email, days, repo, config) do
    at = DateTime.add(DateTime.utc_now(), -days * 86_400)

    Ingest.hook(
      %{"session_id" => id, "hook_event_name" => "SessionStart", "geared_config" => config},
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "github.com/#{repo}",
        "x-geared-time" => "#{DateTime.to_unix(at)}"
      }
    )

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", id),
                    attr("request_id", "r-#{id}"),
                    attr("user.email", email),
                    attr("cost_usd", 1.0)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  test "the snapshot of a session has the sorted names of its lists, and nil for a list an older client did not send" do
    item = &%{"name" => &1, "scope" => "project"}

    # An older client sent only the hash of CLAUDE.md.
    start("s0", "ana@acme.dev", 2, "acme/api", %{"CLAUDE.md" => "0000000000000000"})

    start("s1", "ana@acme.dev", 1, "acme/api", %{
      "CLAUDE.md" => "bbbbbbbbbbbbbbbb",
      "skills" => [item.("review"), item.("deploy")],
      "mcp_servers" => [item.("linear"), item.("github"), item.("github")],
      "plugins" => [],
      "rules" => %{"allow" => 9, "deny" => 1}
    })

    snapshots = Map.new(Configs.snapshots(["s0", "s1", "s1"]), fn {{id, _fp}, s} -> {id, s} end)

    assert %{
             parts: %{"CLAUDE.md" => "bbbbbbbbbbbbbbbb"},
             skills: ["deploy", "review"],
             mcp_servers: ["github", "linear"],
             plugins: []
           } = snapshots["s1"]

    assert %{skills: nil, mcp_servers: nil, plugins: nil} = snapshots["s0"]
  end
end
