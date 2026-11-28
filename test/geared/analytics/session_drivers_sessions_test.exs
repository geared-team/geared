defmodule Geared.Analytics.SessionDriversSessionsTest do
  use Geared.DataCase, async: true

  @moduletag :pull_requests

  alias Geared.Ingest
  alias Geared.Analytics.{SessionDrivers, Timing}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  # One interactive Claude Code session of `email`: a prompt `hours_ago`
  # hours before now, a model request `seconds` later and one call of each
  # tool in `tools`.
  defp session(id, email, hours_ago, tools, seconds \\ 600) do
    at = DateTime.add(DateTime.utc_now(), -hours_ago * 3600)

    record = fn name, offset, extra ->
      %{
        "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, offset), :nanosecond)}",
        "body" => %{"stringValue" => "claude_code.#{name}"},
        "attributes" => [attr("session.id", id), attr("user.email", email)] ++ extra
      }
    end

    records =
      [
        record.("user_prompt", 0, [attr("prompt_length", "40")]),
        record.("api_request", seconds, [attr("request_id", "r-#{id}"), attr("cost_usd", "2.0")])
      ] ++
        for {tool, i} <- Enum.with_index(tools) do
          record.("tool_result", 30 + i, [
            attr("tool_name", tool),
            attr("success", "true"),
            attr("tool_use_id", "#{id}-#{i}")
          ])
        end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  defp merged(session, number) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "pr_urls" => ["https://github.com/acme/web/pull/#{number}"]
      },
      %{"x-geared-agent" => "claude_code"}
    )

    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/web/pull/#{number}",
      repo: "acme/web",
      number: number,
      state: "merged",
      opened_at: DateTime.add(now, -86_400),
      merged_at: DateTime.add(now, -3600),
      closed_at: DateTime.add(now, -3600),
      synced_at: now
    })
  end

  test "sessions/1: the work type, the signals, the deliveries and the human time of each session" do
    # a1 and a2 of ana run at the same time. a1 edits a file and merges a
    # pull request. a3 only reads, alone, a day later.
    session("a1", "ana@acme.dev", 3, ["Edit", "Skill"])
    session("a2", "ana@acme.dev", 3, ["Read"], 300)
    session("a3", "ana@acme.dev", 27, ["Read"])
    merged("a1", 1)

    now = DateTime.utc_now()

    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      person: nil,
      agent: nil
    }

    rows = Map.new(SessionDrivers.sessions(filters), &{&1.root, &1})

    assert %{type: "code", deliveries: 1, delivered: 1, escapes: 0, cost: 2.0} = rows["a1"]
    assert %{type: "reading", deliveries: 0, delivered: 0} = rows["a2"]
    assert %{skill: true, parallel: true} = rows["a1"].signals
    assert %{skill: false, parallel: true} = rows["a2"].signals
    assert %{parallel: false} = rows["a3"].signals
    # No turn sends a permission mode, so plan mode is not known.
    refute Map.has_key?(rows["a1"].signals, :plan)

    # While a1 and a2 run, each one gets half of the time. So the sessions
    # add up to the human time of ana.
    human = Timing.human_seconds(filters).people["ana@acme.dev"]
    assert human > 0
    assert_in_delta Enum.sum_by(Map.values(rows), & &1.hours) * 3600, human, 1.0e-6
    assert rows["a2"].hours < rows["a3"].hours / 2 + 1.0e-9
  end
end
