defmodule Geared.Analytics.MergedChangesTest do
  # The time zone is global, so this file does not run with the others.
  use Geared.DataCase, async: false

  alias Geared.Ingest
  alias Geared.Analytics.{Outcomes, Overview}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session with one request. A nil cost is a request
  # without a price.
  defp session(id, team, email, cost, at) do
    common = [attr("session.id", id), attr("user.email", email)]
    price = if cost, do: [attr("cost_usd", "#{cost}")], else: []

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => common ++ [attr("request_id", "r-#{id}")] ++ price
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp pull_request(session, number, merged_at) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/acme/api/pull/#{number}"}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/#{number}",
      repo: "acme/api",
      number: number,
      title: "Change #{number}",
      state: "merged",
      opened_at: DateTime.add(merged_at, -86_400),
      merged_at: merged_at,
      closed_at: merged_at,
      synced_at: merged_at
    })
  end

  setup do
    now = DateTime.utc_now(:second)
    at = DateTime.add(now, -3 * 3600)
    merged_at = DateTime.add(now, -3600)

    # ana: $30, two pull requests, one merged 10 days ago (outside the window).
    session("a1", "platform", "ana@acme.com", 30.0, at)
    pull_request("a1", 1, merged_at)
    pull_request("a1", 2, DateTime.add(now, -10 * 86_400))
    # cy: $12, one pull request. bo: no price, one pull request.
    session("c1", "platform", "cy@acme.com", 12.0, at)
    pull_request("c1", 3, merged_at)
    session("u1", "data", "bo@acme.com", nil, at)
    pull_request("u1", 4, merged_at)

    filters = %{
      teams: :all,
      person: nil,
      agent: nil,
      since: DateTime.add(now, -2 * 86_400),
      until: DateTime.add(now, 3600)
    }

    %{filters: filters, merged_at: merged_at}
  end

  test "the merged changes are the pull requests merged in the window, with the cost of their sessions",
       %{
         filters: filters
       } do
    changes = Outcomes.merged(filters)
    by_number = Map.new(changes, &{&1.number, &1})
    assert by_number |> Map.keys() |> Enum.sort() == [1, 3, 4]
    assert by_number[1].title == "Change 1"

    # The session of #1 also made #2, so #1 gets half of its cost, also
    # when #2 merged in another window.
    assert_in_delta by_number[1].cost, 15.0, 0.001
    assert_in_delta by_number[3].cost, 12.0, 0.001
    assert by_number[4].cost == nil

    deliveries = Map.new(Overview.by_person(filters), &{&1.person, &1.deliveries})

    for {person, n} <- Enum.frequencies_by(changes, & &1.person) do
      assert deliveries[person] == n
    end
  end

  test "the local time of a change follows the time zone of the dashboard", %{
    filters: filters,
    merged_at: merged_at
  } do
    before = Application.get_env(:geared, :timezone)
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")

    on_exit(fn ->
      if before,
        do: Application.put_env(:geared, :timezone, before),
        else: Application.delete_env(:geared, :timezone)
    end)

    [change | _] = Outcomes.merged(filters)
    expected = merged_at |> DateTime.to_naive() |> NaiveDateTime.add(-3 * 3600)
    assert NaiveDateTime.compare(change.local, expected) == :eq
  end
end
