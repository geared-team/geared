defmodule Geared.RollupsTest do
  # The job holds a lock for all rollup writes until the end of the test
  # transaction, so tests that run the job do not run at the same time.
  use Geared.DataCase, async: false

  alias Geared.{Analytics, Ingest, Repo, Rollups}
  alias Geared.Analytics.{Savings, Supervision, TurnClasses}

  @sha "b07bb86e93222e276ea5f7b40607a5ed925b2f97"

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  defp log(name, session, at, team, attrs) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => name},
                  "attributes" => [
                    attr(
                      if(String.starts_with?(name, "codex"),
                        do: "conversation.id",
                        else: "session.id"
                      ),
                      session
                    )
                    | Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp metric(name, session, at, team, value, attrs) do
    Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => name,
                  "sum" => %{
                    "aggregationTemporality" => 1,
                    "dataPoints" => [
                      %{
                        "timeUnixNano" => nanos(at),
                        "asDouble" => value,
                        "attributes" => [
                          attr("session.id", session)
                          | Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                        ]
                      }
                    ]
                  }
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp hook(agent, body, at, headers \\ %{}) do
    Ingest.hook(
      body,
      Map.merge(
        %{"x-geared-agent" => agent, "x-geared-time" => "#{DateTime.to_unix(at)}"},
        headers
      )
    )
  end

  # A Claude Code session of `email` with turns, requests, tools, a skill,
  # a permission prompt and a commit.
  defp claude(id, email, team, start, opts \\ []) do
    at = fn s -> DateTime.add(start, s) end
    who = ["user.email": email]
    source = if opts[:headless], do: [query_source: "sdk"], else: []

    for {s, i} <- Enum.with_index([0, 1500, 2400]) do
      log("claude_code.user_prompt", id, at.(s), team, who ++ [prompt_length: 10 + i * 30])

      # The hook prompt with its features, in the second of the
      # OpenTelemetry prompt. The first turn ends with a question.
      hook(
        "claude_code",
        %{
          "session_id" => id,
          "hook_event_name" => "UserPromptSubmit",
          "prompt_length" => 10 + i * 30,
          "permission_mode" => "default",
          "own_length" => Enum.at(~w(1-19 20-99 20-99), i),
          "paste_ratio" => "none",
          "structure" => [],
          "ack" => Enum.at(~w(approve none none), i)
        },
        at.(s)
      )

      hook(
        "claude_code",
        %{"session_id" => id, "hook_event_name" => "Stop", "ended_with_question" => i == 0},
        at.(s + 600)
      )

      log(
        "claude_code.api_request",
        id,
        at.(s + 300),
        team,
        who ++
          source ++
          [
            request_id: "#{id}-r#{i}",
            model: Enum.at(["claude-opus-5-5", "claude-sonnet-5-5"], rem(i, 2)),
            cost_usd: 0.25 + i,
            input_tokens: 100,
            output_tokens: 2_000,
            cache_read_tokens: 150_000 + i * 60_000,
            cache_creation_tokens: 3_000
          ]
      )

      log(
        "claude_code.tool_result",
        id,
        at.(s + 200),
        team,
        who ++
          [
            tool_name: Enum.at(["Bash", "Read", "WebFetch"], i),
            tool_use_id: "#{id}-t#{i}",
            success: i != 2,
            tool_result_size_bytes: 45_000 * i,
            tool_parameters: JSON.encode!(%{"full_command" => "mix test"})
          ]
      )

      hook(
        "claude_code",
        %{
          "session_id" => id,
          "hook_event_name" => "PostToolUse",
          "tool_use_id" => "#{id}-t#{i}",
          "tool_name" => Enum.at(["Bash", "Read", "WebFetch"], i),
          "tool_result_bytes" => 41_000 * i
        },
        at.(s + 200)
      )
    end

    log(
      "claude_code.tool_result",
      id,
      at.(100),
      team,
      who ++
        [
          tool_name: "Skill",
          tool_use_id: "#{id}-skill",
          success: true,
          tool_result_size_bytes: 12_000,
          tool_parameters: JSON.encode!(%{"skill_name" => "phoenix"})
        ]
    )

    log(
      "claude_code.tool_decision",
      id,
      at.(150),
      team,
      who ++
        [tool_name: "Bash", decision: "accept", source: "user_temporary", tool_use_id: "#{id}-t0"]
    )

    metric("claude_code.active_time.total", id, at.(2500), team, 300.0, who ++ [type: "user"])
    metric("claude_code.active_time.total", id, at.(2500), team, 900.0, who ++ [type: "cli"])

    if opts[:commit] do
      metric("claude_code.commit.count", id, at.(1000), team, 1.0, who)

      hook(
        "claude_code",
        %{
          "session_id" => id,
          "tool_use_id" => "#{id}-commit",
          "tool_input" => %{"command" => "git commit -m x"},
          "tool_response" => %{"stdout" => "[main b07bb86] x"}
        },
        at.(1000),
        %{"x-geared-repo" => "git@github.com:acme/api.git", "x-geared-head" => @sha}
      )

      hook(
        "claude_code",
        %{
          "session_id" => id,
          "tool_use_id" => "#{id}-pr",
          "tool_input" => %{"command" => "gh pr create --fill"},
          "tool_response" => %{"stdout" => "https://github.com/acme/api/pull/#{opts[:commit]}"}
        },
        at.(1100),
        %{"x-geared-repo" => "git@github.com:acme/api.git", "x-geared-head" => @sha}
      )
    end
  end

  # A Codex session with a subagent thread that has its own session ID.
  defp codex(id, email, team, start) do
    at = fn s -> DateTime.add(start, s) end
    who = ["user.email": email]
    log("codex.user_prompt", id, at.(0), team, who ++ [prompt_length: 50])

    for {session, s} <- [{id, 120}, {"#{id}-thread", 240}] do
      log(
        "codex.sse_event",
        session,
        at.(s),
        team,
        who ++
          [
            "event.kind": "response.completed",
            model: "gpt-5.6-terra",
            input_token_count: 30_000,
            cached_token_count: 20_000,
            output_token_count: 800
          ]
      )
    end
  end

  defp link(id, at) do
    hook(
      "codex",
      %{
        "session_id" => id,
        "hook_event_name" => "SubagentStop",
        "agent_id" => "#{id}-thread",
        "agent_type" => "worker"
      },
      at
    )
  end

  # Every page function, for one set of filters.
  defp pages(f) do
    period = Analytics.period(f)
    cost_flow = Geared.Analytics.CostFlow.rows(f)

    # The cost flow keeps all spend, also the spend of subagent threads.
    assert_in_delta Enum.sum_by(cost_flow, & &1.cost), Analytics.total_spend(f), 1.0e-6

    %{
      headline: Analytics.headline(f),
      models: Analytics.models(f),
      cost_by_team: Analytics.cost_by_team(f),
      tokens: Analytics.tokens(f),
      series: {Analytics.series(f, "hour"), Analytics.series(f, "day")},
      overview: period,
      cost_flow: cost_flow,
      findings: Analytics.findings(f, period.overview),
      attention: Analytics.attention(f),
      supervision: Analytics.supervision(f),
      people: Analytics.people(f),
      by_type: Analytics.cost_by_type(f),
      tools: Analytics.context_by_tool(f),
      skills: Analytics.skills(f),
      savings: Savings.estimates(f),
      permissions: Analytics.permissions(f),
      delivery: Analytics.delivery(f),
      outcomes: Analytics.outcomes(f),
      costs: Geared.Analytics.Query.session_costs(["c1", "c2", "c3", "x1", "x1-thread"]),
      turns:
        Rollups.all("session_turns", f, "SELECT * FROM rows ORDER BY session_id, started_at"),
      agent_seconds:
        Rollups.all(
          "session_hours",
          f,
          "SELECT person, sum(m_agent_seconds) AS seconds FROM rows GROUP BY person"
        )
    }
  end

  # Sums in another order differ in the last digits, and rows with equal
  # sort keys can come in another order.
  defp norm(f) when is_float(f), do: Float.round(f, 6)
  defp norm(%DateTime{} = t), do: t
  defp norm(%NaiveDateTime{} = t), do: t
  defp norm(%Date{} = d), do: d
  defp norm(%MapSet{} = s), do: s
  defp norm(%{__struct__: _} = s), do: s
  defp norm(%{} = m), do: Map.new(m, fn {k, v} -> {k, norm(v)} end)
  defp norm(list) when is_list(list), do: list |> Enum.map(&norm/1) |> Enum.sort()
  defp norm({a, b}), do: {norm(a), norm(b)}
  defp norm(v), do: v

  defp windows(base) do
    all = %{teams: :all, agent: nil, person: nil}
    hour = fn h, m -> DateTime.add(base, h * 3600 + m * 60) end

    [
      # Starts and ends inside an hour, with whole hours between.
      Map.merge(all, %{since: hour.(1, 20), until: hour.(9, 40)}),
      # Inside one hour.
      Map.merge(all, %{since: hour.(2, 10), until: hour.(2, 50)}),
      # On the hours.
      Map.merge(all, %{since: hour.(0, 0), until: hour.(10, 0)}),
      Map.merge(all, %{since: hour.(1, 20), until: hour.(9, 40), teams: ["data"]}),
      Map.merge(all, %{since: hour.(1, 20), until: hour.(9, 40), person: "ana@acme.dev"}),
      Map.merge(all, %{since: hour.(1, 20), until: hour.(9, 40), agent: "codex"})
    ]
  end

  defp assert_same(expected, windows) do
    for {f, before} <- Enum.zip(windows, expected) do
      now = pages(f)

      for {key, value} <- before do
        assert norm(now[key]) == norm(value),
               "#{key} differs for #{inspect(Map.take(f, [:since, :until, :teams, :person, :agent]))}"
      end
    end
  end

  defp stored(table),
    do: Repo.query!("SELECT count(*) FROM #{table}").rows |> hd() |> hd()

  test "pruning cannot restore access to a session with two owners" do
    at = ~U[2026-05-01 12:00:00Z]
    email = "zoe@acme.dev"
    claude("own", email, "web", at)
    claude("shared", email, "web", at)

    log("claude_code.user_prompt", "shared", DateTime.add(at, -1, :day), "web",
      "user.email": "ana@acme.dev",
      prompt_length: 20
    )

    assert Rollups.run() == 2

    filters = %{
      since: at,
      until: DateTime.add(at, 1, :day),
      teams: :all,
      person: email,
      visible: [email]
    }

    sql = "SELECT DISTINCT session_id FROM rows ORDER BY session_id"

    for cutoff <- [-2, 0, 1] do
      Geared.Retention.delete_before(DateTime.add(at, cutoff, :day))
      assert [%{session_id: "own"}] = Rollups.all("session_hours", filters, sql)
    end

    assert [[nil]] =
             Repo.query!(
               "SELECT email_digest FROM pruned_session_owners WHERE session_id = 'shared'"
             ).rows
  end

  test "a member cannot read a root with a foreign thread after raw rows expire" do
    at = ~U[2026-05-01 12:00:00Z]
    email = "ana@acme.dev"
    claude("own", email, "web", at)
    claude("mixed", email, "web", at)
    log("codex.user_prompt", "child", at, "web", "user.email": "bo@acme.dev", prompt_length: 50)

    hook(
      "codex",
      %{"session_id" => "mixed", "hook_event_name" => "SubagentStart", "agent_id" => "child"},
      at
    )

    assert Rollups.run() == 3
    assert %{events: count} = Geared.Retention.delete_before(DateTime.add(at, 1, :day))
    assert count > 0
    assert [[0]] = Repo.query!("SELECT count(*) FROM events WHERE session_id = 'child'").rows

    filters = %{
      since: DateTime.add(at, -1, :day),
      until: DateTime.add(at, 1, :day),
      teams: :all,
      person: email,
      visible: [email]
    }

    sql = "SELECT DISTINCT session_id FROM rows ORDER BY session_id"

    for table <-
          ~w(session_hours session_hour_models session_hour_tools session_hour_decisions session_hour_prompts session_turns session_spans session_savings) do
      assert [%{session_id: "own"}] = Rollups.all(table, filters, sql)
    end

    assert [%{session_id: "mixed"}, %{session_id: "own"}] =
             Rollups.all("session_hours", %{filters | visible: :all}, sql)
  end

  test "batches combine duplicate work without losing later events or starving older sessions" do
    now = DateTime.utc_now()
    claude("a", "a@acme.dev", "api", now)
    claude("b", "b@acme.dev", "api", now)
    for _ <- 1..5, do: Rollups.enqueue(["a", "b"])
    assert Rollups.run(1) == 1
    assert [["b"]] == Repo.query!("SELECT session_id FROM rollup_queue").rows
    assert [["a"]] == Repo.query!("SELECT DISTINCT session_id FROM session_hours").rows
    Rollups.enqueue(["a"])
    assert Rollups.run(1) == 1
    assert [["a"]] == Repo.query!("SELECT session_id FROM rollup_queue").rows
    assert Rollups.run(1) == 1
    assert Rollups.run(1) == 0
  end

  test "compaction preserves the oldest changed hour and a later ownership correction" do
    start = Rollups.floor_hour(DateTime.add(DateTime.utc_now(), -12, :hour))

    add = fn id, h, team ->
      log("claude_code.api_request", id, DateTime.add(start, h, :hour), team,
        request_id: "#{id}-#{h}",
        model: "claude-opus-5-5",
        cost_usd: 1.0
      )
    end

    for id <- ~w(a b c), do: add.(id, 0, "api")
    assert Rollups.run() == 3
    for id <- ~w(a b c), do: add.(id, 6, "api")
    add.("b", 2, "api")
    add.("c", 7, "web")
    assert Rollups.run(1) == 1

    window = %{since: start, until: DateTime.add(start, 9, :hour), teams: ["api"]}
    # Only the two requests of a and the stored request of b belong here.
    assert Analytics.headline(window).cost == 3.0
    assert Analytics.headline(%{window | teams: ["web"]}).cost == 3.0
    assert Rollups.run() == 2
    assert Analytics.headline(window).cost == 5.0
    assert Analytics.headline(%{window | teams: ["web"]}).cost == 3.0
  end

  test "late events replace only the affected hours and resume at the preceding turn" do
    start = Rollups.floor_hour(DateTime.add(DateTime.utc_now(), -8, :hour))

    event = fn seconds, kind, data ->
      %{
        session_id: "long",
        time: DateTime.add(start, seconds),
        agent: "codex",
        source: "hook",
        name: kind,
        kind: kind,
        attributes: %{},
        data: data
      }
    end

    initial =
      for h <- 0..6,
          row <- [
            event.(h * 3600, "turn_start", %{"prompt_id" => "#{h}"}),
            event.(h * 3600 + 10, "request", %{"cost_usd" => 1.0}),
            event.(h * 3600 + 30, "turn_end", %{"session_crons" => rem(h, 2)})
          ],
          do: row

    alias Geared.Activity
    assert Activity.insert(Activity.Event, initial) == 21
    assert Rollups.run() == 1

    # A replaced row gets a new tuple address, even in a single transaction.
    addresses = fn table, column ->
      Repo.query!("SELECT ctid::text FROM #{table} WHERE session_id = 'long' ORDER BY #{column}").rows
      |> Enum.map(&hd/1)
    end

    before_hours = addresses.("session_hours", "hour")
    before_turns = addresses.("session_turns", "started_at")

    assert Activity.insert(Activity.Event, [
             event.(6 * 3600 + 25, "request", %{"cost_usd" => 2.0}),
             event.(4 * 3600 + 20, "interrupt", %{"source" => "user"})
           ]) == 2

    assert Rollups.status().pending?
    assert Rollups.run(1) == 1
    refute Rollups.status().pending?

    after_hours = addresses.("session_hours", "hour")
    assert Enum.count(after_hours) == 7
    assert before_hours -- after_hours == [Enum.at(before_hours, 4), Enum.at(before_hours, 6)]
    assert Enum.take(before_turns, 3) == Enum.take(addresses.("session_turns", "started_at"), 3)

    assert [[9.0]] =
             Repo.query!("SELECT sum(cost) FROM session_days WHERE session_id = 'long'").rows

    assert_same_as_full("long")

    # An additional prompt source can change how the entire history is grouped.
    assert Activity.insert(Activity.Event, [
             event.(6 * 3600 + 40, "prompt", %{
               "prompt_id" => "0",
               "command_name" => "fix",
               "command_source" => "user"
             })
           ]) == 1

    assert Rollups.run() == 1
    assert_same_as_full("long")
  end

  defp assert_same_as_full(id) do
    rows = fn ->
      for table <-
            ~w(session_hours session_hour_models session_days session_turns session_spans session_savings session_hour_health session_hour_sources) do
        Repo.query!("SELECT * FROM #{table} WHERE session_id = $1", [id]).rows |> Enum.sort()
      end
    end

    incremental = rows.()
    Rollups.refresh([id])
    assert incremental == rows.()
  end

  test "a late prompt before the retention limit supplies the wait of a retained decision" do
    {:ok, _} = Geared.Retention.save_setting(%{"raw_days" => "32"})
    limit = Rollups.retention_limit()

    insert = fn seconds, kind, data ->
      Geared.Activity.insert(Geared.Activity.Event, [
        %{
          session_id: "delayed",
          time: DateTime.add(limit, seconds),
          agent: "claude_code",
          source: "hook",
          name: kind,
          kind: kind,
          attributes: %{},
          data: Map.put(data, "tool", "Bash")
        }
      ])
    end

    insert.(60, "tool_decision", %{"decided_by" => "user", "decision" => "accept"})
    assert Rollups.run() == 1

    wait = fn ->
      Repo.query!("SELECT wait FROM session_hour_prompts WHERE session_id = 'delayed'").rows
    end

    assert [[nil]] = wait.()
    insert.(-60, "permission_request", %{})
    assert [[0]] = Repo.query!("SELECT count(*) FROM rollup_queue").rows
    assert Rollups.run() == 1
    assert [[120.0]] = wait.()
  end

  test "the upgrade rebuilds human time from turns after raw events expire" do
    past = DateTime.add(DateTime.utc_now(), -40, :day)
    log("claude_code.user_prompt", "old", past, "api", prompt_length: 40)
    log("claude_code.api_request", "old", DateTime.add(past, 900), "api", request_id: "old")
    assert Rollups.run() == 1
    {:ok, _} = Geared.Retention.save_setting(%{"raw_days" => "32"})
    Geared.Retention.run(DateTime.utc_now())
    assert [[0]] = Repo.query!("SELECT count(*) FROM events WHERE session_id = 'old'").rows

    Repo.query!("UPDATE rollup_state SET version = 1")

    Repo.query!(
      "UPDATE session_spans SET ended_at = started_at + interval '15 minutes' WHERE session_id = 'old'"
    )

    assert Rollups.upgrade()

    assert [[300]] =
             Repo.query!(
               "SELECT extract(epoch FROM ended_at - started_at)::int FROM session_spans WHERE session_id = 'old'"
             ).rows
  end

  test "a corrected owner also applies to summaries after raw events expire" do
    past = DateTime.add(DateTime.utc_now(), -40, :day)
    log("claude_code.api_request", "transfer", past, "api", request_id: "old", cost_usd: 2.0)
    assert Rollups.run() == 1
    {:ok, _} = Geared.Retention.save_setting(%{"raw_days" => "32"})
    Geared.Retention.run(DateTime.utc_now())

    log("claude_code.api_request", "transfer", DateTime.utc_now(), "web",
      request_id: "new",
      cost_usd: 1.0
    )

    filters = %{
      since: DateTime.add(past, -1, :day),
      until: DateTime.add(past, 1, :day),
      teams: ["api"]
    }

    assert Analytics.headline(filters).cost == 0
    assert Rollups.run() == 1
    assert Analytics.headline(filters).cost == 0
    assert Analytics.headline(%{filters | teams: ["web"]}).cost == 2.0
  end

  test "a savings window uses only the requests inside its partial hour" do
    start = Rollups.floor_hour(DateTime.add(DateTime.utc_now(), -4, :hour))

    for m <- [5, 10] do
      log("claude_code.api_request", "small", DateTime.add(start, m, :minute), "api",
        model: "claude-opus-5-5",
        input_tokens: 1000,
        request_id: "part-#{m}"
      )
    end

    window = fn m -> %{since: start, until: DateTime.add(start, m, :minute), teams: :all} end
    assert Rollups.run() == 1
    assert Savings.estimates(window.(5)).combined == 0
    assert_in_delta Savings.estimates(window.(10)).combined, 0.002, 1.0e-8
    Repo.delete_all("events")
    assert_in_delta Savings.estimates(window.(11)).combined, 0.004, 1.0e-8
  end

  test "the first signal build includes historical metrics without session facts" do
    at = DateTime.add(DateTime.utc_now(), -7200)

    Repo.insert_all("metric_points", [
      %{
        session_id: "old",
        time: at,
        source: "otel",
        name: "tokens",
        agent: "codex",
        value: 1.0,
        attributes: %{}
      }
    ])

    Repo.query!("UPDATE rollup_state SET signals_ready = false")
    filters = %{teams: :all, since: Rollups.floor_hour(at), until: DateTime.utc_now()}
    assert [anonymous] = Analytics.Health.rows(filters)
    Rollups.initialize_signals()
    assert stored("session_hour_health") == 1
    assert [anonymous] == Analytics.Health.rows(filters)
  end

  test "pages give the same result from rollups and from raw rows" do
    base = DateTime.utc_now() |> DateTime.add(-30 * 3600) |> Rollups.floor_hour()
    at = fn h, m -> DateTime.add(base, h * 3600 + m * 60) end

    # c1 starts before every window and crosses the hour edges. c2 has rows
    # on both sides of the 3:00 edge. c3 is a claude -p run of another team.
    claude("c1", "ana@acme.dev", "platform", at.(0, 40), commit: 7)
    claude("c2", "ana@acme.dev", "platform", at.(2, 35))
    claude("c3", "bo@acme.dev", "data", at.(4, 59), headless: true)
    codex("x1", "bo@acme.dev", "data", at.(6, 5))

    # A batch that arrives twice.
    claude("c2", "ana@acme.dev", "platform", at.(2, 35))

    hook(
      "claude_code",
      %{
        "session_id" => "c1",
        "hook_event_name" => "SessionStart",
        "geared_config" => %{"CLAUDE.md" => "abc"}
      },
      at.(0, 40)
    )

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/7",
      repo: "acme/api",
      number: 7,
      state: "merged",
      additions: 10,
      opened_at: DateTime.truncate(at.(1, 30), :second),
      merged_at: DateTime.truncate(at.(3, 0), :second),
      commit_shas: [@sha],
      synced_at: DateTime.utc_now(:second)
    })

    # Before the job, every session is in the queue, so pages read raw rows.
    raw = Enum.map(windows(base), &pages/1)
    assert stored("session_hours") == 0

    assert Rollups.run() == 5
    assert stored("rollup_queue") == 0

    assert stored("session_hours") > 0 and stored("session_turns") > 0 and
             stored("session_spans") > 0

    assert stored("session_savings") > 0 and stored("session_hour_decisions") > 0

    assert_same(raw, windows(base))

    # The numbers are not empty, so the comparison can fail.
    [first | _] = raw
    assert first.headline.cost > 1
    assert first.overview.overview.total.human_hours > 0
    assert first.savings.combined > 0
    assert [_ | _] = first.permissions
    assert first.overview.overview.total.deliveries == 1
    assert Enum.any?(first.agent_seconds, &(&1.seconds > 0))
    assert Enum.any?(first.turns, &(TurnClasses.classify(&1) == "answer"))

    # Late rows: an older prompt and a turn end of c2, and the link of the
    # Codex thread to its main session.
    log("claude_code.user_prompt", "c2", at.(2, 59), "platform",
      "user.email": "ana@acme.dev",
      prompt_length: 5
    )

    hook("claude_code", %{"session_id" => "c2", "hook_event_name" => "Stop"}, at.(3, 1))
    link("x1", at.(6, 30))

    # Force the raw reference for the changed sessions before comparing stored results.
    Rollups.enqueue(["c2", "x1"])
    late = Enum.map(windows(base), &pages/1)
    refute late == raw
    assert Rollups.run() == 3
    assert_same(late, windows(base))

    # The thread is part of its main session now.
    assert %{"x1" => _} = Geared.Analytics.Query.session_costs(["x1"])

    # A commit of the main session changes the rows of its thread too.
    hook(
      "codex",
      %{
        "session_id" => "x1",
        "tool_use_id" => "x1-commit",
        "tool_input" => %{"command" => "git commit -m y"},
        "tool_response" => %{"stdout" => "[main b07bb86] y"}
      },
      at.(6, 40),
      %{"x-geared-repo" => "git@github.com:acme/api.git", "x-geared-head" => @sha}
    )

    committed = Enum.map(windows(base), &pages/1)
    refute committed == late
    assert Rollups.run() == 1
    assert_same(committed, windows(base))
    late = committed

    # A backfill builds the same rows again, in day batches.
    for t <-
          ~w(session_hours session_hour_models session_hour_tools session_hour_decisions session_hour_prompts session_turns session_spans session_savings),
        do: Repo.query!("DELETE FROM #{t}")

    Repo.query!("UPDATE rollup_state SET backfill_before = $1 WHERE id = 1", [DateTime.utc_now()])
    refute Rollups.backfilled?()
    assert_same(late, windows(base))

    assert Stream.repeatedly(&Rollups.backfill/0) |> Enum.find(&(&1 == :done))
    assert Rollups.backfilled?()
    assert stored("session_hours") > 0
    assert_same(late, windows(base))
  end

  test "coverage counts tokens per request across raw, hourly and daily reads" do
    day = DateTime.new!(Date.add(Date.utc_today(), -2), ~T[00:00:00])
    at = DateTime.add(day, 60)

    log("claude_code.api_request", "mixed", at, "data",
      model: "unknown",
      cost_usd: 0.25,
      input_tokens: 1,
      output_tokens: 2,
      cache_read_tokens: 3,
      cache_creation_tokens: 4
    )

    log("claude_code.api_request", "mixed", DateTime.add(at, 1), "data",
      model: "unknown",
      input_tokens: 990
    )

    assert Rollups.run() == 1

    for seconds <- [120, 3600, 86_400] do
      filters = %{teams: ["data"], since: day, until: DateTime.add(day, seconds)}

      assert %{
               tokens: 1000,
               priced_tokens: 10,
               share: 0.01,
               token_coverage_exact?: true,
               at_least?: true
             } =
               Analytics.priced(filters)
    end
  end

  test "the upgrade keeps a partially expired hour unknown when it rebuilds the same day" do
    day = DateTime.new!(Date.add(Date.utc_today(), -60), ~T[00:00:00])
    filters = %{teams: :all, since: day, until: DateTime.add(day, 1, :day)}

    for {second, tokens} <- [{10, 100}, {20, 200}, {3600, 500}] do
      log("claude_code.api_request", "history", DateTime.add(day, second), "data",
        cost_usd: 1,
        input_tokens: tokens
      )
    end

    assert Rollups.run() == 1
    Repo.query!("UPDATE rollup_state SET version = 3")
    Repo.query!("UPDATE session_hours SET priced_tokens = NULL")
    Repo.query!("UPDATE session_days SET priced_tokens = NULL")
    Geared.Retention.delete_before(DateTime.add(day, 15))

    assert Rollups.upgrade()
    assert Rollups.run() == 1
    refute Rollups.upgrade()

    assert %{tokens: 800, cost: 3.0, priced_tokens: nil, share: nil, token_coverage_exact?: false} =
             Analytics.priced(filters)

    assert %{tokens: 300, priced_tokens: nil, token_coverage_exact?: false} =
             Analytics.priced(%{filters | until: DateTime.add(day, 1, :hour)})

    assert %{tokens: 500, priced_tokens: 500, share: 1.0, token_coverage_exact?: true} =
             Analytics.priced(%{filters | since: DateTime.add(day, 1, :hour)})
  end

  test "repricing a complete request set preserves earlier metrics that expired in the same hour" do
    hour = DateTime.add(DateTime.utc_now(), -60, :day) |> Rollups.floor_hour()
    metric("claude_code.active_time.total", "retained", hour, "data", 30.0, type: "user")

    log("claude_code.api_request", "retained", DateTime.add(hour, 60), "data",
      cost_usd: 1,
      input_tokens: 50
    )

    assert Rollups.run() == 1
    Repo.query!("UPDATE session_hours SET priced_tokens = NULL")
    Repo.query!("UPDATE rollup_state SET version = 3")
    Geared.Retention.delete_before(DateTime.add(hour, 30))
    assert Rollups.upgrade()
    assert Rollups.run() == 1

    for table <- ~w(session_hours session_days) do
      assert [[30.0, 50]] =
               Repo.query!("SELECT m_human_seconds, priced_tokens FROM #{table}").rows
    end
  end

  test "the timing upgrade preserves the raw backfill position and runs only once" do
    Ingest.ingest("logs", Geared.Fixtures.otlp("claude_logs"))
    before = Rollups.floor_hour(DateTime.utc_now())

    for position <- [nil, before] do
      Repo.query!("UPDATE rollup_state SET version = 1, backfill_before = $1 WHERE id = 1", [
        position
      ])

      assert Rollups.upgrade()
      assert Rollups.backfill_before() == position
      refute Rollups.upgrade()
    end

    Repo.query!("UPDATE rollup_state SET version = $1 WHERE id = 1", [Rollups.version() + 1])
    refute Rollups.upgrade()
    assert Rollups.backfill_before() == before
  end

  test "whole days keep the completed summary while an existing session refreshes" do
    day =
      DateTime.utc_now() |> DateTime.add(-4 * 86_400) |> Rollups.floor_hour() |> Map.put(:hour, 0)

    at = fn d, h, m -> DateTime.add(day, d * 86_400 + h * 3600 + m * 60) end

    # c1 and c3 cross a UTC midnight. c2 is inside day 1, c4 at the end of
    # day 2.
    claude("c1", "ana@acme.dev", "platform", at.(0, 23, 20), commit: 7)
    claude("c2", "ana@acme.dev", "platform", at.(1, 10, 5))
    claude("c3", "bo@acme.dev", "data", at.(1, 23, 30), headless: true)
    codex("x1", "bo@acme.dev", "data", at.(2, 1, 15))
    link("x1", at.(2, 1, 40))
    claude("c4", "ana@acme.dev", "platform", at.(2, 21, 50))

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/7",
      repo: "acme/api",
      number: 7,
      state: "merged",
      additions: 10,
      opened_at: DateTime.truncate(at.(0, 23, 40), :second),
      merged_at: DateTime.truncate(at.(1, 9, 0), :second),
      commit_shas: [@sha],
      synced_at: DateTime.utc_now(:second)
    })

    all = %{teams: :all, agent: nil, person: nil}
    inside = Map.merge(all, %{since: at.(0, 21, 10), until: at.(2, 22, 20)})

    windows = [
      # Part of day 0, all of day 1, part of day 2, with edges in hours.
      inside,
      # Whole days only.
      %{inside | since: at.(0, 0, 0), until: at.(3, 0, 0)},
      %{inside | teams: ["data"]},
      %{inside | person: "ana@acme.dev"},
      %{inside | agent: "codex"}
    ]

    raw = Enum.map(windows, &pages/1)
    assert Rollups.run() == 6
    assert stored("session_days") > 0
    assert_same(raw, windows)

    [first | _] = raw
    assert first.overview.overview.total.deliveries == 1
    assert first.headline.sessions == 5

    # A late request updates the existing session without changing ownership.
    log("claude_code.api_request", "c2", at.(1, 12, 0), "platform",
      "user.email": "ana@acme.dev",
      request_id: "c2-late",
      model: "claude-opus-5-5",
      cost_usd: 4.0
    )

    assert Rollups.status().pending?
    assert_same(raw, windows)
    assert Rollups.run() == 1
    refute Rollups.status().pending?
    assert %DateTime{} = Rollups.status().refreshed_at
    assert_in_delta Analytics.headline(inside).cost, first.headline.cost + 4.0, 0.000001

    refreshed = Enum.map(windows, &pages/1)
    Rollups.enqueue(["c2"])
    assert_same(refreshed, windows)
  end

  test "supervision follows the turns that cross the window start" do
    base = DateTime.utc_now() |> DateTime.add(-30 * 3600) |> Rollups.floor_hour()
    claude("c1", "ana@acme.dev", "platform", DateTime.add(base, 50 * 60))

    f = %{
      since: DateTime.add(base, 3600),
      until: DateTime.add(base, 3 * 3600),
      teams: :all,
      agent: nil,
      person: nil
    }

    # The turn from 0:50 to 1:00 is cut at 1:00: the window keeps the turns
    # from 1:15 to 1:25 and from 1:30 to 1:40, and the waits between them.
    [ana] = Supervision.load(f)
    assert_in_delta ana.agent_hours * 60, 20, 0.01
    assert Analytics.attention(f).prompts == 2
  end

  test "the backfill waits as long as its last day took, so it never holds the database" do
    assert Geared.Rollups.Worker.next_tick(:more, 0, 2_000) == 1_000
    assert Geared.Rollups.Worker.next_tick(:more, 8_000, 2_000) == 8_000
    assert Geared.Rollups.Worker.next_tick(:done, 8_000, 2_000) == 2_000
  end
end
