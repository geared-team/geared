defmodule Geared.Analytics.TimelineTest do
  use Geared.DataCase, async: true

  alias Geared.Analytics.Timeline
  alias Geared.Ingest

  @sha "a07bb86e93222e276ea5f7b40607a5ed925b2f96"

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp request(session, at, team) do
    resource = if team, do: [attr("team.name", team)], else: []

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => resource},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("request_id", "req-#{System.unique_integer([:positive])}"),
                    attr("user.email", "ana@acme.dev"),
                    attr("model", "claude-sonnet-5-5"),
                    attr("cost_usd", "1.0")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp headers(repo, at),
    do: %{
      "x-geared-agent" => "claude_code",
      "x-geared-repo" => "git@github.com:#{repo}.git",
      "x-geared-head" => @sha,
      "x-geared-time" => "#{DateTime.to_unix(at, :millisecond)}"
    }

  defp start(session, repo, at) do
    Ingest.hook(
      %{
        "session_id" => session,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{"claude_md" => "0123456789abcdef"}
      },
      headers(repo, at)
    )
  end

  defp commit(session, repo, at) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "toolu_#{System.unique_integer([:positive])}",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main a07bb86] x"}
      },
      headers(repo, at)
    )
  end

  defp window(now, days \\ 5),
    do: %{since: DateTime.add(now, -days, :day), until: now, teams: :all, agent: nil}

  defp by_label(rows), do: Map.new(rows, &{&1.label, &1.counts |> Map.values() |> Enum.sum()})

  test "a session counts in each repository and each day in which it worked" do
    now = DateTime.utc_now()
    day1 = DateTime.add(now, -3, :day)
    day2 = DateTime.add(now, -2, :day)

    # s1 commits in two repositories. s2 starts in acme/web and runs on two
    # days. s3 has no repository.
    request("s1", day1, nil)
    commit("s1", "acme/web", day1)
    commit("s1", "acme/api", day1)
    request("s2", day1, nil)
    start("s2", "acme/web", day1)
    request("s2", day2, nil)
    request("s3", day2, nil)

    t = Timeline.repos(window(now))

    assert t.bucket == "day"
    assert Enum.map(t.rows, & &1.label) == ["acme/api", "acme/web", "No repository"]
    assert by_label(t.rows) == %{"acme/api" => 1, "acme/web" => 3, "No repository" => 1}
    assert Enum.map(t.rows, & &1.key) == ["acme/api", "acme/web", nil]
    # s2 is a dot on two days but one session of one person.
    assert Enum.map(t.rows, &{&1.sessions, &1.people}) == [{1, 1}, {2, 1}, {1, 1}]

    # Every bucket of a row is in the bucket list, so the chart draws it.
    for row <- t.rows, bucket <- Map.keys(row.counts), do: assert(bucket in t.buckets)
  end

  test "after 8 rows by first day, the rest go into Other, and a session without a team into No team" do
    now = DateTime.utc_now()

    for i <- 1..10 do
      at = DateTime.add(now, -(11 - i), :day)
      request("s#{i}", at, "team-#{i}")
    end

    request("s0", DateTime.add(now, -1, :hour), nil)

    t = Timeline.teams(window(now, 20))

    assert Enum.map(t.rows, & &1.label) ==
             Enum.map(1..8, &"team-#{&1}") ++ ["Other", "No team"]

    assert %{"Other" => 2, "No team" => 1} = by_label(t.rows)
    assert t.rows |> by_label() |> Map.values() |> Enum.sum() == 11
  end

  test "the bucket follows the length of the window" do
    now = DateTime.utc_now()
    assert Timeline.bucket(%{since: DateTime.add(now, -2, :day), until: now}) == "hour"
    assert Timeline.bucket(%{since: DateTime.add(now, -31, :day), until: now}) == "day"
    assert Timeline.bucket(%{since: DateTime.add(now, -90, :day), until: now}) == "week"
  end
end
