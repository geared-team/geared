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

  test "a named group sums its sessions and pull requests once, and the rest is one row" do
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

    fp = Map.new(Configs.configs(filters()), &{&1.parts["CLAUDE.md"], &1.fingerprint})

    {:ok, group} =
      Configs.create_group(%{name: "new rules", fingerprints: [fp[a], fp[b], "gone"]})

    {:ok, other} = Configs.create_group(%{name: "only c", fingerprints: [fp[c]]})

    %{groups: [new, only_c]} = Configs.page(filters(), [group, other])

    assert %{group: ^group, sessions: 2, merged: 2} = new
    assert Enum.sort(new.fingerprints) == Enum.sort([fp[a], fp[b]])
    # (1 + 3) / 2 sessions, and 4 over the 2 distinct pull requests.
    assert new.spend_per_session == 2.0
    assert new.spend_per_change == 2.0
    assert %{sessions: 1, merged: 0, spend_per_session: 8.0, spend_per_change: nil} = only_c

    %{groups: [^new, rest]} = Configs.page(filters(), [group])
    assert %{group: nil, sessions: 1, fingerprints: [_]} = rest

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
