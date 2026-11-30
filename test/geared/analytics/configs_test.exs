defmodule Geared.Analytics.ConfigsTest do
  use Geared.DataCase, async: true

  @moduletag :pull_requests

  alias Geared.Analytics.Configs
  alias Geared.Ingest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  # A session that starts with each configuration of `hashes` (a resumed
  # session sends a new start), costs `cost` and links the pull requests
  # `prs`.
  defp session(id, hashes, cost, prs) do
    at = DateTime.add(DateTime.utc_now(), -86_400)
    headers = %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}

    for hash <- hashes do
      Ingest.hook(
        %{
          "session_id" => id,
          "hook_event_name" => "SessionStart",
          "geared_config" => %{"CLAUDE.md" => hash}
        },
        headers
      )
    end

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
                    attr("cost_usd", cost)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    for number <- prs do
      Ingest.hook(
        %{
          "session_id" => id,
          "tool_use_id" => "t-#{id}-#{number}",
          "pr_urls" => ["https://github.com/acme/cfg/pull/#{number}"]
        },
        headers
      )
    end
  end

  defp merged!(number) do
    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/cfg/pull/#{number}",
      repo: "acme/cfg",
      number: number,
      state: "merged",
      opened_at: DateTime.add(now, -86_400),
      merged_at: DateTime.add(now, -3600),
      closed_at: DateTime.add(now, -3600),
      synced_at: now
    })
  end

  defp filters do
    until = DateTime.utc_now()
    %{since: DateTime.add(until, -30 * 86_400), until: until, teams: :all}
  end

  test "a resumed session has each of its fingerprints, and a group has the sessions of all of them" do
    a = "aaaaaaaaaaaaaaaa"
    b = "bbbbbbbbbbbbbbbb"
    c = "cccccccccccccccc"

    # s2 changed its configuration from a to b in the session, and s1 and
    # s2 share pull request 1.
    session("s1", [a], 1.0, [1])
    session("s2", [a, b], 3.0, [1, 2])
    session("s3", [c], 8.0, [])
    merged!(1)
    merged!(2)

    configs = Configs.configs(filters())
    fp = Map.new(configs, &{&1.parts["CLAUDE.md"], &1.fingerprint})

    # The pull request that s1 and s2 share counts once for a.
    assert %{sessions: 2, merged: 2, spend_per_change: 2.0} =
             Enum.find(configs, &(&1.fingerprint == fp[a]))

    by_session = Configs.fingerprints(filters())
    assert Enum.sort(by_session["s2"]) == Enum.sort([fp[a], fp[b]])
    assert by_session["s3"] == [fp[c]]

    {:ok, _} = Configs.create_group(%{name: "new rules", fingerprints: [fp[a], fp[b], "gone"]})
    assert Enum.sort(Configs.group_session_ids(filters(), "new rules")) == ["s1", "s2"]
    assert Configs.group_session_ids(filters(), "no such group") == []
  end

  test "a group needs a name that no other group has, and a configuration" do
    assert {:ok, _} = Configs.create_group(%{name: " security MCP ", fingerprints: ["f1"]})

    assert {:error, changeset} =
             Configs.create_group(%{name: "security MCP", fingerprints: ["f2"]})

    assert "a group has this name" in errors_on(changeset).name

    assert {:error, changeset} = Configs.create_group(%{name: "empty", fingerprints: []})
    assert "select at least one configuration" in errors_on(changeset).fingerprints
  end
end
