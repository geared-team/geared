defmodule Geared.Analytics.TeamWeeksTest do
  use Geared.DataCase, async: false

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

  defp merged(session, number, merged_at, attrs \\ %{}) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/acme/api/pull/#{number}"}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    Geared.Fixtures.pull_request!(
      Map.merge(
        %{
          url: "https://github.com/acme/api/pull/#{number}",
          repo: "acme/api",
          number: number,
          state: "merged",
          opened_at: DateTime.add(merged_at, -3600),
          merged_at: merged_at,
          closed_at: merged_at,
          synced_at: DateTime.utc_now(:second)
        },
        attrs
      )
    )
  end

  setup do
    anchor = TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -14 * 86_400))
    %{anchor: anchor, filters: %{teams: :all, visible: []}}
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

  test "the turn practices: plan share, relay share and the median prompt bucket" do
    Geared.DataCase.min_group_turns(50)
    blank = Map.new(Geared.Analytics.TurnClasses.features(), &{&1, nil})
    tuple = fn turns, features -> blank |> Map.merge(features) |> Map.put(:turns, turns) end

    tuples = [
      tuple.(30, %{own_length: "100-499", paste_ratio: "none", permission_mode: "default"}),
      tuple.(10, %{own_length: "20-99", paste_ratio: "none", permission_mode: "plan"}),
      tuple.(10, %{
        own_length: "1-19",
        ack: "continue",
        paste_ratio: "none",
        previous_status: "completed",
        after_question: false,
        permission_mode: "default"
      }),
      tuple.(10, %{})
    ]

    # 10 of the 50 turns with a mode are in plan mode. Relay: 10 continue of
    # 40 steering and 10 relay turns. Buckets: 10 short, 10 mid, 30 long.
    assert %{plan_share: 0.2, relay_share: 0.2, prompt_length: 3} =
             TeamWeeks.turn_practices(tuples)

    # 49 turns are too few for a share of turn classes.
    assert %{plan_share: nil, relay_share: nil, prompt_length: nil} =
             TeamWeeks.turn_practices([tuple.(49, %{permission_mode: "plan"})])
  end

  test "the practices come from hook prompts, tool decisions and MCP tool calls", %{
    anchor: anchor,
    filters: filters
  } do
    Geared.DataCase.min_group_turns(1)
    at = DateTime.add(anchor, 86_400)

    # Three prompts in plan mode and one instruction in the default mode.
    for {mode, length, i} <- [
          {"plan", "20-99", 1},
          {"plan", "20-99", 2},
          {"plan", "20-99", 3},
          {"default", "100-499", 4}
        ] do
      Ingest.hook(
        %{
          "session_id" => "h1",
          "hook_event_name" => "UserPromptSubmit",
          "prompt_id" => "h1-#{i}",
          "prompt_origin" => "human",
          "user_email" => "ana@acme.com",
          "permission_mode" => mode,
          "own_length" => length,
          "paste_ratio" => "none",
          "ack" => "none"
        },
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(DateTime.add(at, i * 60))}",
          "x-geared-team" => "web"
        }
      )
    end

    # One approval by a rule and one by hand, and calls of two MCP servers.
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [
            %{
              "logRecords" =>
                for {name, extra, i} <- [
                      {"tool_decision", [attr("source", "config"), attr("decision", "accept")],
                       1},
                      {"tool_decision",
                       [attr("source", "user_temporary"), attr("decision", "accept")], 2},
                      {"tool_result", [attr("tool_name", "mcp__grafana__query_range")], 3},
                      {"tool_result", [attr("tool_name", "mcp__linear__get_issue")], 4},
                      {"tool_result", [attr("tool_name", "mcp__linear__list_issues")], 5},
                      {"tool_result", [attr("tool_name", "Read")], 6}
                    ] do
                  %{
                    "timeUnixNano" => nanos(DateTime.add(at, i * 60)),
                    "body" => %{"stringValue" => "claude_code.#{name}"},
                    "attributes" =>
                      [
                        attr("session.id", "o1"),
                        attr("user.email", "ana@acme.com"),
                        attr("tool_use_id", "call-#{i}")
                      ] ++ extra
                  }
                end
            }
          ]
        }
      ]
    })

    [row] = TeamWeeks.rows(filters, anchor, 0, 0)

    assert %{team: "web", plan_share: 0.75, relay_share: +0.0, auto_approve: 0.5} = row
    # The median prompt is in the bucket 20-99.
    assert Enum.at(TeamWeeks.prompt_buckets(), row.prompt_length) == "20-99"
    # Two servers in one of the two sessions of the week.
    assert row.mcp_servers == 1.0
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
    merged("p1", 2, DateTime.add(at, 9000), %{reverted_at: DateTime.add(at, 20_000)})
    merged("d1", 3, DateTime.add(at, 9000), %{merge_checks: "failure"})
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
      assert row.slip == team.escape
    end

    assert %{slip: 0.5, deliveries: 2} = Enum.find(rows, &(&1.team == "platform"))
    assert %{slip: 1.0, deliveries: 1} = Enum.find(rows, &(&1.team == "data"))
  end

  test "a team week with too few people has no numbers", %{anchor: anchor, filters: filters} do
    Geared.DataCase.min_group_size(2)
    at = DateTime.add(anchor, 3600)
    session("p1", "platform", "ana@acme.com", 30.0, 600, at)
    session("p2", "platform", "cy@acme.com", 30.0, 600, at)
    session("d1", "data", "bo@acme.com", 10.0, 600, at)
    # The next week, platform has one person left.
    session("p3", "platform", "ana@acme.com", 30.0, 600, DateTime.add(at, 7 * 86_400))

    rows = TeamWeeks.rows(filters, anchor, 0, 1)

    assert [
             %{team: "data", week: 0, withheld: true} = data,
             %{team: "platform", week: 0, withheld: false, people: 2},
             %{team: "platform", week: 1, withheld: true} = later
           ] = rows

    refute Map.has_key?(data, :spend)
    refute Map.has_key?(later, :human_hours)

    # A group of people that the viewer may all see is not small for the
    # viewer.
    assert [%{team: "data", withheld: true}, _, %{week: 1, withheld: false}] =
             TeamWeeks.rows(%{filters | visible: ["ana@acme.com", "cy@acme.com"]}, anchor, 0, 1)
  end
end
