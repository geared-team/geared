defmodule Geared.Analytics.PeopleTest do
  use Geared.DataCase, async: true

  alias Geared.{Analytics, Ingest}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp prompt(session, email, team, at) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("user.email", email),
                    attr("prompt_length", "40")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  setup do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    days = &DateTime.add(now, -round(&1 * 86_400))

    prompt("a1", "ana@acme.com", "platform", days.(2))
    # Exactly 14 days ago is idle, and a little less is not.
    prompt("b1", "bo@acme.com", "platform", days.(14))
    prompt("c1", "cy@acme.com", "data", days.(13.9))
    # 40 days ago: idle, and not active in the last 30 days.
    prompt("d1", "di@acme.com", "data", days.(40))
    # Older than 90 days: not a seat holder any more.
    prompt("e1", "ed@acme.com", "data", days.(91))

    # Cursor sends the person on its hook rows.
    Ingest.hook(
      %{"conversation_id" => "k1", "hook_event_name" => "stop", "user_email" => "ana@acme.com"},
      %{
        "x-geared-agent" => "cursor",
        "x-geared-team" => "platform",
        "x-geared-time" => "#{DateTime.to_unix(days.(1))}"
      }
    )

    %{now: now, filters: %{teams: :all, agent: nil, person: nil}}
  end

  test "counts active people and lists idle seat holders for each agent with seats", %{
    now: now,
    filters: f
  } do
    assert [claude, cursor] =
             Analytics.seats(f, %{"claude_code" => 10, "cursor" => 2}, now)

    assert %{agent: "claude_code", seats: 10, active: 3} = claude
    assert Enum.map(claude.idle, & &1.person) == ["di@acme.com", "bo@acme.com"]
    assert %{agent: "cursor", active: 1, idle: []} = cursor
  end

  test "the idle list follows the team and person filters", %{now: now, filters: f} do
    seats = %{"claude_code" => 10}

    assert [%{idle: [%{person: "di@acme.com"}]}] =
             Analytics.seats(%{f | teams: ["data"]}, seats, now)

    assert [%{active: 1, idle: []}] = Analytics.seats(%{f | person: "ana@acme.com"}, seats, now)
  end
end
