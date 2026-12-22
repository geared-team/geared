defmodule Geared.Analytics.TeamWeeksTest do
  use Geared.DataCase, async: true, group: :shared_keys

  alias Geared.{Analytics, Ingest}
  alias Geared.Analytics.TeamWeeks

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  defp capture_times do
    body = Geared.Fixtures.otlp("claude_interactive_logs")

    for(r <- body["resourceLogs"], s <- r["scopeLogs"], l <- s["logRecords"], do: l)
    |> Enum.map(&String.to_integer(&1["timeUnixNano"]))
  end

  # The events of the capture, in seconds from its first prompt: prompts
  # at 0, 10.8 and 16.9 s, and requests at 1.4, 1.9 and 12.1 s.
  defp offsets do
    times = Enum.sort(capture_times())
    Enum.map(times, &((&1 - hd(times)) / 1.0e9))
  end

  # The human segments of one capture run from the first prompt to the last
  # one, 16.9 s.
  defp capture_seconds, do: List.last(offsets())

  # An OpenTelemetry session with `events` as `{name, seconds after at}`.
  defp otel(id, email, team, at, events) do
    records =
      for {name, offset} <- events do
        %{
          "timeUnixNano" => nanos(DateTime.add(at, offset)),
          "body" => %{"stringValue" => "claude_code.#{name}"},
          "attributes" =>
            [attr("session.id", id), attr("user.email", email)] ++
              if(name == "api_request", do: [attr("request_id", "#{id}-#{offset}")], else: [])
        }
      end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  # The real capture of an interactive Claude Code session (prompts at 0,
  # 10.8 and 16.9 s), moved to `at`, with its own session ID, person and
  # team. The capture has one redacted request ID for all requests, so each
  # request gets its own, or ingest keeps only the first one.
  defp captured(id, email, team, at) do
    body = Geared.Fixtures.otlp("claude_interactive_logs")
    t0 = Enum.min(capture_times())

    update_in(body, ["resourceLogs", Access.all()], fn r ->
      r
      |> update_in(["resource", "attributes"], &[attr("team.name", team) | &1])
      |> update_in(["scopeLogs", Access.all(), "logRecords", Access.all()], fn l ->
        offset = String.to_integer(l["timeUnixNano"]) - t0

        attributes =
          Enum.map(l["attributes"], fn
            %{"key" => "session.id"} -> attr("session.id", id)
            %{"key" => "user.email"} -> attr("user.email", email)
            %{"key" => "request_id"} -> attr("request_id", "#{id}-#{offset}")
            a -> a
          end)

        %{
          l
          | "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond) + offset}",
            "attributes" => attributes
        }
      end)
    end)
    |> then(&Ingest.ingest("logs", &1))
  end

  # A session with a human prompt, a priced request and a Stop hook
  # `seconds` later, as in the overview test.
  defp session(id, team, email, cost, seconds, at) do
    common = [attr("session.id", id), attr("user.email", email)]

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => common ++ [attr("prompt_length", "40")]
                },
                %{
                  "timeUnixNano" => nanos(DateTime.add(at, seconds)),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    common ++ [attr("request_id", "r-#{id}"), attr("cost_usd", "#{cost}")]
                }
              ]
            }
          ]
        }
      ]
    })

    Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, %{
      "x-geared-agent" => "claude_code",
      "x-geared-time" => "#{DateTime.to_unix(at) + seconds}"
    })
  end

  defp merged(session, number, merged_at) do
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
      state: "merged",
      opened_at: DateTime.add(merged_at, -3600),
      merged_at: merged_at,
      closed_at: merged_at,
      synced_at: DateTime.utc_now(:second)
    })
  end

  setup do
    anchor = TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -14 * 86_400))
    %{anchor: anchor, filters: %{teams: :all}}
  end

  test "parallel sessions: run time of the sessions over the active time of each person", %{
    anchor: anchor,
    filters: filters
  } do
    at = DateTime.add(anchor, 86_400)
    # Ana: two captures 5 s apart overlap (active 5 s more than one), and a
    # third one later runs alone.
    captured("a1", "ana@acme.com", "platform", at)
    captured("a2", "ana@acme.com", "platform", DateTime.add(at, 5))
    captured("a3", "ana@acme.com", "platform", DateTime.add(at, 600))
    # Bo works in one session at a time, in the same team.
    captured("b1", "bo@acme.com", "platform", at)
    # The next week, Ana runs two sessions that start together.
    captured("a4", "ana@acme.com", "platform", DateTime.add(at, 7 * 86_400))
    captured("a5", "ana@acme.com", "platform", DateTime.add(at, 7 * 86_400))

    l = capture_seconds()
    [w0, w1] = TeamWeeks.rows(filters, anchor, 0, 1)

    assert %{team: "platform", week: 0} = w0
    # Run time: 2 l + l for Ana and l for Bo. Active time: (l + 5) + l for
    # Ana and l for Bo.
    assert_in_delta w0.parallel, 4 * l / (3 * l + 5), 1.0e-6
    assert_in_delta w0.human_hours * 3600, 3 * l + 5, 1.0e-3
    assert_in_delta w1.parallel, 2.0, 1.0e-6
  end

  test "a long turn stops running 15 minutes after the last human action", %{
    anchor: anchor,
    filters: filters
  } do
    at = DateTime.add(anchor, 86_400)
    # A 40-minute turn without a human action: its human segment stops
    # after 15 minutes, but the session stays in a turn.
    otel("long", "ana@acme.com", "platform", at, [{"user_prompt", 0}, {"api_request", 2400}])
    # A second session from minute 10 to minute 38, with 2-minute turns and
    # waits under 15 minutes.
    otel("short", "ana@acme.com", "platform", at, [
      {"user_prompt", 600},
      {"api_request", 720},
      {"user_prompt", 1200},
      {"api_request", 1320},
      {"user_prompt", 1800},
      {"api_request", 1920},
      {"user_prompt", 2280}
    ])

    [w0] = TeamWeeks.rows(filters, anchor, 0, 0)
    # Active from minute 0 to 38. This pins a known limit: the long session
    # runs only for its first 15 minutes, although its turn goes on for 40,
    # and the short one runs from minute 10 to 38.
    assert_in_delta w0.human_hours * 60, 38, 1.0e-6
    assert_in_delta w0.parallel, 43 / 38, 1.0e-6
  end

  test "a session over the edge of two weeks counts in each week with its own part", %{
    anchor: anchor,
    filters: filters
  } do
    edge = DateTime.add(anchor, 7 * 86_400)
    captured("e1", "ana@acme.com", "platform", DateTime.add(edge, -7))
    captured("e2", "ana@acme.com", "platform", DateTime.add(edge, -7))

    [w0, w1] = TeamWeeks.rows(filters, anchor, 0, 1)
    assert_in_delta w0.human_hours * 3600, 7, 1.0e-3
    assert_in_delta w1.human_hours * 3600, capture_seconds() - 7, 1.0e-3
    assert_in_delta w0.parallel, 2.0, 1.0e-6
    assert_in_delta w1.parallel, 2.0, 1.0e-6
  end

  test "the overview and team weeks use the hook team only without an OpenTelemetry team", %{
    anchor: anchor
  } do
    at = DateTime.add(anchor, 3600)
    session("otel", "data", "ana@acme.com", 10.0, 600, at)

    for {id, number} <- [{"hook", 1}, {"otel", 2}] do
      Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, %{
        "x-geared-agent" => "claude_code",
        "x-geared-team" => "platform"
      })

      merged(id, number, DateTime.add(at, 900))
    end

    {since, until} = TeamWeeks.window(anchor, 0)
    filters = %{teams: ["Platform"], since: since, until: until, agent: nil}
    assert [%{team: "platform", deliveries: 1}] = Analytics.overview(filters).teams
    assert [%{team: "platform", deliveries: 1}] = TeamWeeks.rows(filters, anchor, 0, 0)
  end

  test "the outcomes of one week equal the team rows of the overview", %{
    anchor: anchor,
    filters: filters
  } do
    at = DateTime.add(anchor, 7 * 86_400 + 3600)
    session("p1", "platform", "ana@acme.com", 30.0, 7200, at)
    session("p2", "platform", "cy@acme.com", 12.0, 1800, DateTime.add(at, 600))
    session("d1", "data", "bo@acme.com", 10.0, 3600, at)
    merged("p1", 1, DateTime.add(at, 9000))
    merged("p1", 2, DateTime.add(at, 9000))
    merged("d1", 3, DateTime.add(at, 9000))
    # A merge in the week before must stay out of week 1.
    session("p0", "platform", "ana@acme.com", 5.0, 600, DateTime.add(anchor, 3600))
    merged("p0", 4, DateTime.add(anchor, 7200))

    {since, until} = TeamWeeks.window(anchor, 1)
    overview = Analytics.overview(Map.merge(filters, %{since: since, until: until, agent: nil}))

    rows = TeamWeeks.rows(filters, anchor, 1, 1)
    assert Enum.map(rows, & &1.team) == ["data", "platform"]

    for row <- rows do
      team = Enum.find(overview.teams, &(&1.team == row.team))
      assert row.deliveries == team.deliveries
      assert_in_delta row.human_hours, team.human_hours, 1.0e-9
      assert_in_delta row.spend, team.spend, 1.0e-9
      assert row.leverage == team.ratio
      assert row.cost == team.spend_per_delivery
    end

    assert %{deliveries: 2} = Enum.find(rows, &(&1.team == "platform"))
    assert %{deliveries: 1} = Enum.find(rows, &(&1.team == "data"))
  end

  test "a team week of one person has its numbers", %{anchor: anchor, filters: filters} do
    session("d1", "data", "bo@acme.com", 10.0, 600, DateTime.add(anchor, 3600))

    assert [%{team: "data", week: 0, spend: spend, human_hours: hours}] =
             TeamWeeks.rows(filters, anchor, 0, 1)

    assert spend > 0
    assert hours > 0
  end
end
