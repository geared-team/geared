defmodule Geared.Analytics.SkillsTest do
  use Geared.DataCase, async: false

  alias Geared.{Ingest, Rollups}
  alias Geared.Analytics.Skills

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One interactive Claude Code session through the ingest paths: a human
  # prompt, a priced request, the Stop hook `human_seconds` later, and the
  # OpenTelemetry signals of each skill run in `runs`:
  #
  # - `{:activated, name}`: a `skill_activated` event.
  # - `{:tool, name}`: a Skill tool call with `tool_parameters`.
  # - `{:command, name}`: a prompt that runs a slash command.
  defp session(id, team, email, at, opts) do
    common = [attr("session.id", id), attr("user.email", email)]
    human_seconds = Keyword.get(opts, :human_seconds, 600)

    runs =
      for {{type, name}, i} <- Enum.with_index(Keyword.get(opts, :runs, [])) do
        time = nanos(DateTime.add(at, 10 + i))

        case type do
          :activated ->
            %{
              "timeUnixNano" => time,
              "body" => %{"stringValue" => "claude_code.skill_activated"},
              "attributes" => common ++ [attr("skill.name", name)]
            }

          :tool ->
            %{
              "timeUnixNano" => time,
              "body" => %{"stringValue" => "claude_code.tool_result"},
              "attributes" =>
                common ++
                  [
                    attr("tool_name", "Skill"),
                    attr("tool_use_id", "#{id}-#{i}"),
                    attr("success", "true"),
                    attr("tool_parameters", Jason.encode!(%{"skill_name" => name}))
                  ]
            }

          :command ->
            %{
              "timeUnixNano" => time,
              "body" => %{"stringValue" => "claude_code.user_prompt"},
              "attributes" =>
                common ++
                  [
                    attr("prompt_length", 7),
                    attr("command_name", name),
                    attr("command_source", "custom")
                  ]
            }
        end
      end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" =>
                [
                  %{
                    "timeUnixNano" => nanos(at),
                    "body" => %{"stringValue" => "claude_code.user_prompt"},
                    "attributes" => common ++ [attr("prompt_length", "40")]
                  },
                  %{
                    "timeUnixNano" => nanos(DateTime.add(at, human_seconds)),
                    "body" => %{"stringValue" => "claude_code.api_request"},
                    "attributes" =>
                      common ++
                        [attr("request_id", "r-#{id}"), attr("cost_usd", opts[:cost] || 1.0)]
                  }
                ] ++ runs
            }
          ]
        }
      ]
    })

    headers = %{"x-geared-agent" => "claude_code", "x-geared-team" => team}

    if installed = opts[:installed] do
      Ingest.hook(
        %{
          "session_id" => id,
          "hook_event_name" => "SessionStart",
          "geared_config" => %{"skills" => installed}
        },
        Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at)}")
      )
    end

    Ingest.hook(
      %{"session_id" => id, "hook_event_name" => "Stop"},
      Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at) + human_seconds}")
    )

    for number <- Keyword.get(opts, :prs, []), do: merged(id, number, opts[:reverted])
  end

  defp merged(session, number, reverted) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "pr_urls" => ["https://github.com/acme/api/pull/#{number}"]
      },
      %{"x-geared-agent" => "claude_code"}
    )

    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/#{number}",
      repo: "acme/api",
      number: number,
      state: "merged",
      opened_at: DateTime.add(now, -86_400),
      merged_at: DateTime.add(now, -3600),
      closed_at: DateTime.add(now, -3600),
      reverted_at: if(reverted, do: DateTime.add(now, -600)),
      synced_at: now
    })
  end

  defp filters(visible \\ :all) do
    now = DateTime.utc_now()

    %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      person: nil,
      agent: nil,
      visible: visible
    }
  end

  defp skill(page, name), do: Enum.find(page.aggregates.skills, &(&1.name == name))

  defp ago(hours),
    do: DateTime.add(DateTime.utc_now(), -hours * 3600) |> DateTime.truncate(:second)

  # Platform: ana runs review and hello (by its folder name), and an unnamed
  # skill. bruno lists review, deploy and hello, and runs nothing. Growth:
  # carla runs review through the Skill tool and a slash command, dave
  # runs nothing. carla also runs standup, a custom command that is in no
  # list, so not a skill.
  defp team_data do
    session("p1", "platform", "ana@acme.com", ago(5),
      runs: [{:activated, "review"}, {:activated, "hello-dir"}, {:activated, "custom_skill"}]
    )

    session("p2", "platform", "bruno@acme.com", ago(4),
      installed: [
        %{"name" => "review", "scope" => "project"},
        %{"name" => "deploy", "scope" => "personal"},
        %{"name" => "hello", "scope" => "project", "folder" => "hello-dir"}
      ]
    )

    session("g1", "growth", "carla@acme.com", ago(3),
      runs: [
        {:tool, "review"},
        {:command, "review"},
        {:activated, "review"},
        {:command, "standup"},
        {:command, "custom"}
      ]
    )

    session("g2", "growth", "dave@acme.com", ago(2), installed: [])
  end

  test "adoption: the share of the active people of each team who used each skill" do
    team_data()
    page = Skills.page(filters())

    rows = Map.new(page.aggregates.heatmap, &{&1.team, &1})
    assert rows["platform"].active == 2
    assert rows["platform"].shares == %{"review" => 1, "hello" => 1}
    # One session ran review three ways: carla counts once.
    assert rows["growth"].active == 2
    assert rows["growth"].shares == %{"review" => 1}
  end

  test "installed and used: dead skills show, folder names map to the skill name" do
    team_data()
    page = Skills.page(filters())

    assert %{installed: 1, used: 2, sessions: 2, scopes: ["project"]} = skill(page, "review")
    assert %{installed: 1, used: 0} = skill(page, "deploy")
    assert %{installed: 1, used: 1} = skill(page, "hello")
    refute skill(page, "hello-dir")
    refute skill(page, "standup")
    assert page.aggregates.unnamed == 1
    # bruno and dave sent lists. Four people were active.
    assert page.aggregates.reporting == 2
    assert page.aggregates.active == 4

    assert skill(page, "review").last_used
    assert Enum.at(skill(page, "review").trend, -1) == 0.5
  end

  test "an older client with a hash adds no installed skill" do
    session("o1", "platform", "ana@acme.com", ago(5), runs: [{:activated, "review"}])

    Ingest.hook(
      %{
        "session_id" => "o1",
        "hook_event_name" => "SessionStart",
        "geared_config" => %{"skills" => "0123456789abcdef"}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(ago(5))}"}
    )

    page = Skills.page(filters())
    assert %{installed: 0, used: 1} = skill(page, "review")
    assert page.aggregates.reporting == 0
  end

  test "the minimum group hides small teams, small skill rows and other people" do
    min_group_size(3)
    team_data()

    # Two teams of two people: each is small, together they show as one row.
    page = Skills.page(filters([]))
    assert [%{withheld: :people}, %{withheld: :people}, other] = page.aggregates.heatmap
    assert %{team: "Other teams", active: 4, shares: %{"review" => 2}} = other
    # review has three people, deploy one: only review shows.
    assert %{withheld: false} = skill(page, "review")
    assert %{withheld: true} = skill(page, "deploy")
    assert page.people == []

    # A member sees their own row. A lead sees each person.
    assert [%{person: "bruno@acme.com", unused: ["deploy", "hello", "review"]}] =
             Skills.page(filters(["bruno@acme.com"])).people

    assert filters(:all) |> Skills.page() |> Map.fetch!(:people) |> length() == 3

    # One small team alone: the view shows no aggregates.
    assert %{aggregates: nil} = Skills.page(%{filters(["ana@acme.com"]) | teams: ["platform"]})
  end

  test "impact needs #{Skills.min_sessions()} sessions on each side" do
    n = Skills.min_sessions()

    # Sessions with review cost $1 for one merged pull request. The others
    # cost $2 for one, and one in five of their pull requests was reverted.
    for i <- 1..(n - 1) do
      session("s#{i}", "platform", "p#{rem(i, 6)}@acme.com", ago(6),
        runs: [{:activated, "review"}],
        cost: 1.0,
        prs: [i]
      )

      session("c#{i}", "platform", "p#{rem(i, 6)}@acme.com", ago(6),
        cost: 2.0,
        prs: [1000 + i],
        reverted: rem(i, 5) == 0
      )
    end

    [review] = Skills.page(filters()).aggregates.impact
    assert %{skill: "review", sessions: 29, leverage: nil, cost: nil, slip: nil} = review

    session("s#{n}", "platform", "p0@acme.com", ago(6),
      runs: [{:activated, "review"}],
      cost: 1.0,
      prs: [n]
    )

    session("c#{n}", "platform", "p0@acme.com", ago(6),
      cost: 2.0,
      prs: [1000 + n],
      reverted: true
    )

    [review] = Skills.page(filters()).aggregates.impact
    assert review.sessions == n and review.comparable == n
    assert_in_delta review.cost.value, 1.0, 1.0e-9
    assert_in_delta review.cost.comparison, 2.0, 1.0e-9
    assert_in_delta review.cost.difference, -0.5, 1.0e-9
    # Same sessions of 10 min with one delivery each: the same leverage.
    assert_in_delta review.leverage.difference, 0.0, 1.0e-9
    # 0 of 30 against 6 of 30 escaped.
    assert_in_delta review.slip.difference, -6 / 30, 1.0e-9
    assert review.slip.low < review.slip.difference and review.slip.difference < review.slip.high
  end

  describe "cost" do
    # List prices per million tokens (config/config.exs), claude-sonnet-5-5:
    # $0.10 cache read, $2.50 cache write.
    defp log(name, session, at, attrs) do
      Ingest.ingest("logs", %{
        "resourceLogs" => [
          %{
            "resource" => %{"attributes" => [attr("team.name", "platform")]},
            "scopeLogs" => [
              %{
                "logRecords" => [
                  %{
                    "timeUnixNano" => nanos(at),
                    "body" => %{"stringValue" => name},
                    "attributes" =>
                      [attr("session.id", session), attr("user.email", "ana@acme.com")] ++
                        Enum.map(attrs, fn {k, v} -> attr(to_string(k), v) end)
                  }
                ]
              }
            ]
          }
        ]
      })
    end

    defp request(session, at, attrs \\ []) do
      defaults = [
        request_id: "#{session}-#{DateTime.to_unix(at, :microsecond)}",
        model: "claude-sonnet-5-5",
        cache_read_tokens: 50_000
      ]

      log("claude_code.api_request", session, at, Keyword.merge(defaults, attrs))
    end

    defp load(session, at, skill, bytes) do
      log("claude_code.tool_result", session, at,
        tool_name: "Skill",
        tool_use_id: "#{session}-#{skill}-#{DateTime.to_unix(at)}",
        success: true,
        tool_result_size_bytes: bytes,
        tool_parameters: Jason.encode!(%{"skill_name" => skill})
      )
    end

    defp activated(session, at, skill),
      do: log("claude_code.skill_activated", session, at, "skill.name": skill)

    defp installed(session, at, skills) do
      Ingest.hook(
        %{
          "session_id" => session,
          "hook_event_name" => "SessionStart",
          "geared_config" => %{"skills" => skills}
        },
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-team" => "platform",
          "x-geared-time" => "#{DateTime.to_unix(at)}"
        }
      )
    end

    defp cost(name), do: Enum.find(Skills.page(filters()).aggregates.cost, &(&1.skill == name))

    test "load and carry: each run loads, the session carries from its first run on" do
      hour = Rollups.floor_hour(DateTime.add(DateTime.utc_now(), -5 * 3600))
      at = &DateTime.add(hour, &1 * 60)

      installed("c1", at.(-40), [
        %{"name" => "review", "scope" => "project", "body_bytes" => 40_000}
      ])

      request("c1", at.(-30))
      load("c1", at.(5), "review", 22)
      request("c1", at.(10))
      load("c1", at.(20), "review", 22)
      request("c1", at.(30), query_source: "generate_session_title")
      request("c1", at.(70))
      # Another session never ran the skill.
      request("c2", at.(15))
      request("c2", at.(75))

      # 40,000 bytes are 10,000 tokens. Load: 2 runs x 10,000 x $2.50 / 1M =
      # $0.05. Carry from the hour of the first run, once for the session:
      # 2 requests x 10,000 x $0.10 / 1M = $0.002. The request of the hour
      # before, the overhead request and session c2 do not count.
      review = cost("review")
      assert review.loads == 2 and review.sized == 2 and review.tokens == 10_000
      assert_in_delta review.spend, 0.052, 1.0e-9
      assert_in_delta review.per_load, 0.026, 1.0e-9
    end

    test "size: the list of the session, the list of the person, a large result, else unknown" do
      t0 = ago(5)

      installed("s1", t0, [%{"name" => "deploy", "scope" => "personal", "body_bytes" => 8_000}])
      request("s1", DateTime.add(t0, 10))

      # A slash command in a session without a list: the list of the person.
      activated("s2", DateTime.add(t0, 600), "deploy")
      request("s2", DateTime.add(t0, 610))

      # Claude Code: a short Skill tool result, so no size.
      load("s3", DateTime.add(t0, 700), "hello", 22)
      request("s3", DateTime.add(t0, 710))

      # Another agent puts the skill text in the result.
      load("s4", DateTime.add(t0, 800), "big", 6_000)
      request("s4", DateTime.add(t0, 810))

      assert %{tokens: 2_000, sized: 1} = cost("deploy")
      assert %{tokens: 1_500, sized: 1} = cost("big")
      assert %{spend: nil, tokens: nil, per_load: nil, loads: 1} = cost("hello")
    end

    test "installed overhead: description tokens times the requests of each session" do
      t0 = ago(5)

      installed("o1", t0, [
        %{"name" => "review", "scope" => "project", "description_bytes" => 400},
        %{"name" => "deploy", "scope" => "project"}
      ])

      request("o1", DateTime.add(t0, 10))
      request("o1", DateTime.add(t0, 20), agent_id: "a1")
      request("o1", DateTime.add(t0, 30))

      # 400 bytes are 100 tokens, in 3 requests: 100 x 3 x $0.10 / 1M.
      review = cost("review")
      assert_in_delta review.overhead, 3.0e-5, 1.0e-12
      assert review.verdict == :not_used and review.per_load == nil

      # No session with deploy sent a description length.
      assert %{overhead: nil, verdict: :not_used} = cost("deploy")
    end

    test "verdict: from the bands of the impact" do
      band = fn low, high -> %{low: low, high: high} end
      straddle = band.(-0.1, 0.1)
      used = %{sessions: 3}
      impact = %{leverage: straddle, cost: straddle, slip: straddle}

      assert Skills.verdict(%{sessions: 0}, nil) == :not_used
      assert Skills.verdict(used, nil) == :too_few
      assert Skills.verdict(used, %{leverage: nil, cost: nil, slip: nil}) == :too_few
      assert Skills.verdict(used, impact) == :no_gain

      # Leverage is better higher, Cost and Slip lower.
      assert Skills.verdict(used, %{impact | leverage: band.(-0.5, -0.1)}) == :loss
      assert Skills.verdict(used, %{impact | cost: band.(0.1, 0.5)}) == :loss
      assert Skills.verdict(used, %{impact | slip: band.(0.01, 0.1)}) == :loss
      assert Skills.verdict(used, %{impact | leverage: band.(0.1, 0.5)}) == :pays_off
      assert Skills.verdict(used, %{impact | cost: band.(-0.5, -0.1)}) == :pays_off

      # A gain does not hide a loss of Slip, and Slip alone is not a gain.
      loss = %{impact | cost: band.(-0.5, -0.1), slip: band.(0.01, 0.1)}
      assert Skills.verdict(used, loss) == :loss
      assert Skills.verdict(used, %{impact | slip: band.(-0.1, -0.01)}) == :no_gain
    end
  end
end
