defmodule Geared.Demo.Seed do
  @moduledoc "Synthetic activity for the current repository."
  alias Geared.{Accounts, Ingest, Repo, SeedPullRequest, SeedSession}
  alias Geared.Outcomes.{DirectDelivery, PullRequest}

  @teams %{
    "platform" => {~w(ana bruno chen dara emma felix), ["acme/api", "acme/infra"]},
    "data" => {~w(eli fatima gus hugo iris), ["acme/pipelines", "acme/warehouse"]},
    "mobile" => {~w(hana ivo jun kai lena), ["acme/app"]},
    "growth" => {~w(marco nina omar priya quinn rui), ["acme/web", "acme/experiments"]}
  }

  # How often each person starts a session on a weekday: some daily, some
  # rare, and a few who barely started.
  @usage %{
    "ana" => 0.9,
    "bruno" => 0.7,
    "chen" => 0.5,
    "dara" => 0.2,
    "emma" => 0.8,
    "felix" => 0.1,
    "eli" => 0.8,
    "fatima" => 0.6,
    "gus" => 0.3,
    "hugo" => 0.65,
    "iris" => 0.05,
    "hana" => 0.85,
    "ivo" => 0.4,
    "jun" => 0.15,
    "kai" => 0.7,
    "lena" => 0.5,
    "marco" => 0.95,
    "nina" => 0.6,
    "omar" => 0.35,
    "priya" => 0.75,
    "quinn" => 0.25,
    "rui" => 0.55
  }

  @demo_people ~w(ana bruno emma eli fatima hugo marco nina omar priya)

  def load! do
    unless Repo.in_transaction?() and
             Repo.query!("SELECT current_schemas(false)").rows == [[["geared_demo"]]] do
      raise ArgumentError, "Demo data requires a transaction scoped to geared_demo"
    end

    teams =
      for {name, {people, repos}} <- @teams,
          members = Enum.filter(people, &(&1 in @demo_people)),
          members != [],
          into: %{} do
        {:ok, _} = Accounts.create_team(%{name: name})
        {name, {members, repos}}
      end

    populate!(teams)
  end

  def load_standalone!, do: populate!(@teams)

  defp populate!(teams) do
    :rand.seed(:exsss, {7, 11, 2026})
    attr = &SeedSession.attr/2
    nanos = fn t -> "#{DateTime.to_unix(t, :nanosecond)}" end
    uniform = fn a, b -> a + :rand.uniform() * (b - a) end

    hex = fn n ->
      for(_ <- 1..n, into: "", do: Integer.to_string(:rand.uniform(16) - 1, 16))
      |> String.downcase()
    end

    uuid = fn -> "#{hex.(8)}-#{hex.(4)}-4#{hex.(3)}-8#{hex.(3)}-#{hex.(12)}" end

    logs = fn team, records ->
      Ingest.prepare(
        "logs",
        %{
          "resourceLogs" => [
            %{
              "resource" => %{"attributes" => [attr.("team.name", team)]},
              "scopeLogs" => [%{"logRecords" => records}]
            }
          ]
        },
        %{}
      )
    end

    metric = fn team, name, at, value, attrs ->
      Ingest.prepare(
        "metrics",
        %{
          "resourceMetrics" => [
            %{
              "resource" => %{"attributes" => [attr.("team.name", team)]},
              "scopeMetrics" => [
                %{
                  "metrics" => [
                    %{
                      "name" => name,
                      "sum" => %{
                        "aggregationTemporality" => 1,
                        "dataPoints" => [
                          %{
                            "timeUnixNano" => nanos.(at),
                            "asDouble" => value,
                            "attributes" => attrs
                          }
                        ]
                      }
                    }
                  ]
                }
              ]
            }
          ]
        },
        %{}
      )
    end

    now = DateTime.new!(Date.utc_today(), ~T[00:00:00])
    snapshot = DateTime.add(now, -1)
    pr_number = :counters.new(1, [])
    stopped = ~w(felix iris jun omar)

    # Cursor sends hooks only, with the person on each row.
    for {person, team} <- [{"lena", "mobile"}, {"omar", "growth"}, {"nina", "growth"}],
        Map.has_key?(teams, team),
        day <- 28..1//-1,
        Date.day_of_week(Date.add(DateTime.to_date(now), -day)) <= 5,
        not (person in stopped and day <= 14),
        :rand.uniform() < 0.5 do
      start =
        DateTime.new!(Date.add(DateTime.to_date(now), -day), ~T[10:00:00])
        |> DateTime.add(trunc(uniform.(0, 6) * 3600))

      id = uuid.()
      headers = %{"x-geared-agent" => "cursor", "x-geared-team" => team}

      for {event, offset} <- [
            {"beforeSubmitPrompt", 0},
            {"stop", 900},
            {"beforeSubmitPrompt", 1200},
            {"stop", 2400}
          ] do
        Ingest.hook(
          %{
            "conversation_id" => id,
            "hook_event_name" => event,
            "user_email" => "#{person}@acme.dev",
            "prompt_length" => 60
          },
          Map.put(headers, "x-geared-time", "#{DateTime.to_unix(start) + offset}")
        )
      end
    end

    # Changes for the changes page, with an effect in the data after each one.
    # Platform moves its main requests to Sonnet. Growth starts to
    # use a review skill and opens more pull requests. The CI change has no
    # effect, so it shows the overlap warning on the review skill change.
    change_at = fn days_ago ->
      DateTime.new!(Date.add(DateTime.to_date(now), -days_ago), ~T[09:00:00])
    end

    model_switch = change_at.(12)
    review_skill = change_at.(6)

    changes = [
      {model_switch, "Default model is Sonnet 5.5", "platform", nil,
       "Opus stays available with /model. Sonnet costs less per token."},
      {review_skill, "Growth uses the review skill", "growth", nil, nil},
      {change_at.(9), "New CI runners", "growth", "acme/web", "Same checks, faster machines."}
    ]

    since_change? = fn team, change_team, start, at ->
      team == change_team and DateTime.compare(start, at) != :lt
    end

    # The skills of each team in `.claude/skills` of its repositories, with the
    # percent of Claude Code sessions that run each one. Growth adds pr-review
    # with the review skill change. legacy-release and ios-build are installed
    # and never run. Each person also has some personal skills in
    # `~/.claude/skills`. The choices come from the person and the session ID
    # (`:erlang.phash2/2`), so the random numbers of the rest of the seed do not
    # change.
    project_skills = fn team, start ->
      case team do
        "platform" ->
          [{"deploy", 25}, {"incident-runbook", 6}, {"terraform-plan", 12}, {"legacy-release", 0}]

        "data" ->
          [{"dbt-models", 20}, {"backfill", 8}]

        "mobile" ->
          [{"release-notes", 15}, {"ios-build", 0}]

        "growth" ->
          [{"experiment-setup", 10}] ++
            if(since_change?.(team, "growth", start, review_skill),
              do: [{"pr-review", 70}],
              else: []
            )
      end
    end

    personal_skills = fn person ->
      for s <- ~w(elixir phoenix ecto humanizer git-hygiene sql-explain),
          :erlang.phash2({person, s}, 100) < 45,
          do: s
    end

    # The lengths in bytes that the Geared client sends for each installed
    # skill: the description in the front matter and the skill text after it.
    skill_lengths = %{
      "elixir" => {180, 9_000},
      "phoenix" => {210, 14_000},
      "ecto" => {160, 11_000},
      "humanizer" => {240, 6_000},
      "git-hygiene" => {150, 3_500},
      "sql-explain" => {170, 4_200},
      "deploy" => {200, 7_500},
      "incident-runbook" => {260, 18_000},
      "terraform-plan" => {190, 8_000},
      "legacy-release" => {230, 12_000},
      "dbt-models" => {210, 9_500},
      "backfill" => {180, 6_500},
      "release-notes" => {150, 4_000},
      "ios-build" => {200, 10_000},
      "experiment-setup" => {220, 7_000},
      "pr-review" => {250, 11_000},
      "data-platform-runbook" => {300, 120_000}
    }

    installed_skill = fn name, scope ->
      {description, body} = skill_lengths[name]

      %{
        "name" => name,
        "scope" => scope,
        "description_bytes" => description,
        "body_bytes" => body
      }
    end

    first_workday =
      Enum.find(28..22//-1, fn day ->
        Date.day_of_week(Date.add(DateTime.to_date(now), -day)) <= 5
      end)

    people = for {_, {members, _}} <- teams, person <- members, do: person
    rotation = Enum.sort(people -- stopped)

    for {team, {people, repos}} <- teams, person <- people, day <- 28..1//-1 do
      date = Date.add(DateTime.to_date(now), -day)
      weekday = Date.day_of_week(date)
      on_call = person == Enum.at(rotation, rem(day, length(rotation)))
      workday = weekday <= 5 or (person == "marco" and :rand.uniform() < 0.5)
      active = day == first_workday or on_call or (workday and :rand.uniform() < @usage[person])

      if active and not (person in stopped and day <= 14) do
        sessions = if person == "ana", do: Enum.random(4..6), else: Enum.random([1, 1, 2, 3])

        for _ <- 1..sessions do
          id = uuid.()
          agent = if :rand.uniform() < 0.8, do: "claude_code", else: "codex"
          autonomous = :rand.uniform() < 0.15
          email = "#{person}@acme.dev"
          # marco has some sessions of more than 10 hours, from 8:00.
          long = person == "marco" and :rand.uniform() < 0.15
          hours = if long, do: uniform.(10.5, 11.5), else: uniform.(0.3, 6.0)

          # Sessions start in working hours, and end by 18:00 in most cases.
          # Keep evening work on the selected UTC date.
          start_hour =
            cond do
              long -> 8.0
              person == "marco" and :rand.uniform() < 0.3 -> uniform.(19.5, 22.0)
              true -> uniform.(8.5, max(8.5, 18 - hours))
            end

          start =
            DateTime.new!(date, ~T[00:00:00])
            |> DateTime.add(min(trunc(start_hour * 3600), 86_399 - trunc(hours * 3600)))

          finish = DateTime.add(start, trunc(hours * 3600))
          repo = Enum.random(repos)
          switched = since_change?.(team, "platform", start, model_switch)
          session = SeedSession.build(id, agent, email, start, finish, autonomous, switched)
          ids = session.ids

          # The hook sends the time when each of these prompts opens, 5 to 55 s
          # before the decision. One prompt in five has no open, as from a
          # machine without the hook.
          permissions =
            for %{"timeUnixNano" => t} <- session.decisions, :erlang.phash2({id, t}, 5) > 0 do
              opened =
                div(String.to_integer(t), 1_000_000) -
                  1000 * (5 + :erlang.phash2({id, t, :wait}, 51))

              hook(
                %{
                  "session_id" => id,
                  "hook_event_name" => "PermissionRequest",
                  "tool_name" => "Bash"
                },
                %{
                  "x-geared-agent" => "claude_code",
                  "x-geared-team" => team,
                  "x-geared-time" => "#{opened}"
                }
              )
            end

          # Some Claude Code sessions run a personal skill with the Skill tool.
          # Claude Code returns a short line as the tool result, not the skill
          # text, so the result has 20 to 40 bytes.
          personal =
            for name <- ~w(elixir phoenix ecto humanizer),
                agent == "claude_code",
                name in personal_skills.(person),
                :rand.uniform() < 0.15,
                do: name

          project =
            for {name, odds} <- project_skills.(team, start),
                agent == "claude_code",
                :erlang.phash2({id, name}, 100) < odds,
                do: name

          skills =
            for name <- personal,
                do: SeedSession.skill(ids, id, name, SeedSession.at(session.first, 10))

          activations =
            for name <- personal ++ project do
              slash =
                name in project and not autonomous and :erlang.phash2({id, name, :slash}, 2) == 0

              trigger = if slash, do: "user-slash", else: "claude-proactive"

              SeedSession.log(
                SeedSession.at(session.first, 10),
                "claude_code.skill_activated",
                ids ++ [attr.("skill.name", name), attr.("invocation_trigger", trigger)]
              )
            end

          runs =
            if agent == "claude_code" and not autonomous and
                 :erlang.phash2({id, :subagents}, 100) < 40 do
              for run <- 1..Enum.random(1..3) do
                {"a" <> hex.(16), Enum.random(~w(Explore general-purpose Plan)), run}
              end
            else
              []
            end

          subagents =
            for {agent_id, type, run} <- runs, i <- 1..5 do
              attrs =
                ids ++
                  [
                    attr.("query_source", "agent:builtin:#{type}"),
                    attr.("agent_id", agent_id),
                    attr.("agent.name", type),
                    attr.("request_id", "#{id}-#{agent_id}-#{i}")
                  ]

              SeedSession.claude(
                SeedSession.at(session.first, run * 20 + i * 2),
                attrs,
                "claude-opus-5-5",
                %{
                  "input_tokens" => 2,
                  "output_tokens" => 400,
                  "cache_read_tokens" => 47_000,
                  "cache_creation_tokens" => 5_000
                }
              )
            end

          overhead =
            if agent == "claude_code" do
              title =
                SeedSession.claude(
                  SeedSession.at(session.first, 8),
                  ids ++
                    [
                      attr.("query_source", "generate_session_title"),
                      attr.("request_id", "#{id}-title")
                    ],
                  "claude-haiku-5-5",
                  %{"input_tokens" => 900, "output_tokens" => 100}
                )

              [
                title
                | for(
                    t <- session.turns,
                    do:
                      SeedSession.claude(
                        SeedSession.at(t, 97),
                        ids ++
                          [
                            attr.("query_source", "prompt_suggestion"),
                            attr.("request_id", "#{id}-o#{t.index}")
                          ],
                        "claude-opus-5-5",
                        %{"input_tokens" => 750, "output_tokens" => 700}
                      )
                  )
              ]
            else
              []
            end

          # The Geared client sends the names and lengths of the installed
          # skills at the start of each Claude Code session.
          config =
            if agent == "claude_code" do
              installed =
                Enum.map(project_skills.(team, start), &installed_skill.(elem(&1, 0), "project")) ++
                  Enum.map(personal_skills.(person), &installed_skill.(&1, "personal"))

              servers =
                ["claude-in-chrome", "github"] ++
                  if(:erlang.phash2(person, 3) == 0, do: ["linear"], else: [])

              hook(
                %{
                  "session_id" => id,
                  "hook_event_name" => "SessionStart",
                  "geared_config" => %{
                    "skills" => installed,
                    "mcp_servers" => Enum.map(servers, &%{"name" => &1, "scope" => "project"}),
                    "plugins" => [],
                    "rules" => %{"allow" => 3 + :erlang.phash2(person, 30), "deny" => 1}
                  }
                },
                %{
                  "x-geared-agent" => "claude_code",
                  "x-geared-team" => team,
                  "x-geared-repo" => "github.com/#{repo}",
                  "x-geared-time" => "#{DateTime.to_unix(start)}"
                }
              )
            end

          headers = %{"x-geared-agent" => agent, "x-geared-team" => team}

          agent_hooks =
            for {agent_id, type, run} <- runs,
                {event, offset} <- [{"SubagentStart", 0}, {"SubagentStop", 12}] do
              at = SeedSession.at(session.first, run * 20 + offset)

              hook(
                %{
                  "session_id" => id,
                  "hook_event_name" => event,
                  "agent_id" => agent_id,
                  "agent_type" => type
                },
                Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at)}")
              )
            end

          relay = :erlang.phash2(person, 100) / 200

          {typed, _} =
            Enum.map_reduce(session.turns, false, fn turn, question ->
              at = turn.start
              r = :rand.uniform()

              features =
                cond do
                  question ->
                    %{"own_length" => "1-19", "ack" => "approve", "prompt_length" => 6}

                  r < relay ->
                    Enum.random([
                      %{"own_length" => "1-19", "ack" => "continue", "prompt_length" => 8},
                      %{"own_length" => "1-19", "ack" => "continue", "prompt_length" => 8},
                      %{"own_length" => "1-19", "ack" => "retry", "prompt_length" => 9},
                      %{
                        "own_length" => "1-19",
                        "ack" => "none",
                        "paste_ratio" => "high",
                        "structure" => ["stack_trace"],
                        "prompt_length" => 1400
                      }
                    ])

                  r < relay + 0.08 ->
                    %{
                      "permission_mode" => "plan",
                      "own_length" => "100-499",
                      "ack" => "none",
                      "prompt_length" => 300
                    }

                  true ->
                    {bucket, length} =
                      Enum.random([{"20-99", 60}, {"100-499", 120}, {"500-1999", 600}])

                    %{"own_length" => bucket, "ack" => "none", "prompt_length" => length}
                end

              submit =
                hook(
                  Map.merge(
                    %{
                      "session_id" => id,
                      "hook_event_name" => "UserPromptSubmit",
                      "prompt_id" => turn.prompt,
                      "prompt_origin" => "human",
                      "permission_mode" => "default",
                      "paste_ratio" => "none",
                      "paste_estimated" => false,
                      "structure" => []
                    },
                    features
                  ),
                  Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at)}")
                )

              asks = :rand.uniform() < 0.12

              stop =
                hook(
                  %{
                    "session_id" => id,
                    "hook_event_name" => "Stop",
                    "permission_mode" => Map.get(features, "permission_mode", "default"),
                    "prompt_id" => turn.prompt,
                    "background_tasks" => 0,
                    "session_crons" => 0,
                    "ended_with_question" => asks
                  },
                  Map.put(headers, "x-geared-time", "#{DateTime.to_unix(turn.stop)}")
                )

              prompt =
                SeedSession.log(
                  at,
                  "#{agent}.user_prompt",
                  ids ++
                    [
                      attr.("prompt.id", turn.prompt),
                      attr.("prompt_length", features["prompt_length"])
                    ]
                )

              typed_length =
                if features["paste_ratio"] == "high", do: 12, else: features["prompt_length"]

              {{prompt, typed_length, [submit, stop]}, asks}
            end)

          {prompts, lengths, turns} = :lists.unzip3(typed)
          keyboard_seconds = SeedSession.keyboard_seconds(session.turns, lengths)
          tools = Enum.map(session.calls ++ skills, & &1.result)

          records =
            logs.(
              team,
              session.requests ++
                tools ++ session.decisions ++ prompts ++ activations ++ subagents ++ overhead
            )

          keyboard =
            if agent == "claude_code" and not autonomous,
              do:
                metric.(
                  team,
                  "claude_code.active_time.total",
                  finish,
                  keyboard_seconds,
                  ids ++ [attr.("type", "user")]
                )

          cli =
            if agent == "claude_code" do
              metric.(
                team,
                "claude_code.active_time.total",
                finish,
                DateTime.diff(finish, start) / 1,
                ids ++ [attr.("type", "cli")]
              )
            end

          store!([records, keyboard, cli, permissions, config, agent_hooks, turns])

          # Commits and pull requests arrive through the hook.
          if :rand.uniform() < 0.6 do
            commits = Enum.random(1..4)

            made =
              for c <- 1..commits do
                sha = hex.(40)
                at = SeedSession.at(session.last, 80 + 3 * c)

                if agent == "claude_code",
                  do: store!([metric.(team, "claude_code.commit.count", at, 1.0, ids)])

                Ingest.hook(
                  %{
                    "session_id" => id,
                    "tool_use_id" => "#{id}-c#{c}",
                    "tool_input" => %{"command" => "git commit -m change"},
                    "tool_response" => %{"stdout" => "[main #{String.slice(sha, 0, 7)}] change"}
                  },
                  %{
                    "x-geared-agent" => agent,
                    "x-geared-repo" => "git@github.com:#{repo}.git",
                    "x-geared-head" => sha,
                    "x-geared-team" => team,
                    "x-geared-time" => "#{DateTime.to_unix(at)}"
                  }
                )

                {sha, DateTime.truncate(at, :second)}
              end

            shas = Enum.map(made, &elem(&1, 0))
            pr_odds = if since_change?.(team, "growth", start, review_skill), do: 0.9, else: 0.55

            # One roll: a pull request, a direct push of the last commit to the
            # default branch, or neither. A commit is never in both.
            delivery = :rand.uniform()

            if delivery >= pr_odds and delivery < pr_odds + 0.15 do
              {sha, at} = List.last(made)

              Repo.insert!(%DirectDelivery{
                repo: repo,
                sha: sha,
                session_id: id,
                agent: agent,
                committed_at: at,
                synced_at: snapshot
              })
            end

            if delivery < pr_odds do
              :counters.add(pr_number, 1, 1)
              number = 100 + :counters.get(pr_number, 1)
              url = "https://github.com/#{repo}/pull/#{number}"

              Ingest.hook(
                %{
                  "session_id" => id,
                  "tool_use_id" => "#{id}-pr",
                  "tool_input" => %{"command" => "gh pr create --fill"},
                  "tool_response" => %{"stdout" => url}
                },
                %{
                  "x-geared-agent" => agent,
                  "x-geared-team" => team,
                  "x-geared-time" => "#{DateTime.to_unix(finish)}"
                }
              )

              SeedPullRequest.build(
                %{
                  team: team,
                  reviewers: people,
                  repo: repo,
                  number: number,
                  author: person,
                  opened_at: finish,
                  commit_shas: shas
                },
                snapshot
              )
              |> Repo.insert!()
            end
          end
        end
      end
    end

    # Human pull requests in the same repositories, for the baseline. No agent
    # session is linked to them.
    human_number = :counters.new(1, [])

    for {team, {people, repos}} <- teams, repo <- repos, day <- 28..1//-1 do
      date = DateTime.add(now, -day * 86_400)

      for _ <- List.duplicate(nil, Enum.random([0, 0, 1, 1, 2])),
          Date.day_of_week(DateTime.to_date(date)) <= 5 do
        :counters.add(human_number, 1, 1)
        number = 5000 + :counters.get(human_number, 1)
        opened = date |> DateTime.add(trunc(uniform.(8, 18) * 3600)) |> DateTime.truncate(:second)

        SeedPullRequest.build(
          %{
            team: team,
            reviewers: people,
            repo: repo,
            number: number,
            author: Enum.random(people),
            opened_at: opened
          },
          snapshot
        )
        |> Repo.insert!()
      end
    end

    # The seed stores the pull requests after their links, so their first
    # links come here, as after a GitHub sync.
    PullRequest |> Repo.all() |> Enum.map(& &1.url) |> Geared.Outcomes.refresh_first_links()

    for {at, title, team, repo, note} <- changes do
      Repo.insert!(%Geared.Annotations.Annotation{
        at: DateTime.truncate(at, :second),
        title: title,
        team: team,
        repo: repo,
        note: note
      })
    end

    # Sessions for the savings estimates on the context page: small work on
    # Opus, very long sessions, a large skill and a tool with large outputs.
    # The values are fixed, so the random numbers above do not change. The
    # context of each session grows at each request.
    savings_session = fn {team, person}, id, start, n, minutes, opts ->
      model = "claude-opus-5-5"

      ids = [
        attr.("session.id", id),
        attr.("user.email", "#{person}@acme.dev"),
        attr.("prompt.id", id)
      ]

      at = fn minute -> DateTime.add(start, trunc(minute * 60)) end

      requests =
        for i <- 1..n do
          tokens = %{
            "input_tokens" => 300,
            "output_tokens" => opts.output,
            "cache_read_tokens" => opts.context.(i),
            "cache_creation_tokens" => 2_000
          }

          SeedSession.claude(
            at.((i - 1) * minutes / n + 0.1),
            ids ++ [attr.("query_source", "repl_main_thread"), attr.("request_id", "#{id}-#{i}")],
            model,
            tokens
          )
        end

      tools =
        for {{tool, bytes, minute, params}, i} <- Enum.with_index(opts.tools) do
          %{
            "timeUnixNano" => nanos.(at.(minute)),
            "body" => %{"stringValue" => "claude_code.tool_result"},
            "attributes" =>
              ids ++
                [
                  attr.("tool_name", tool),
                  attr.("tool_use_id", "#{id}-t#{i}"),
                  attr.("success", true),
                  attr.("tool_result_size_bytes", bytes),
                  attr.("tool_parameters", JSON.encode!(params))
                ]
          }
        end

      headers = %{"x-geared-agent" => "claude_code", "x-geared-team" => team}

      Ingest.hook(
        %{
          "session_id" => id,
          "hook_event_name" => "UserPromptSubmit",
          "prompt_id" => id,
          "prompt_length" => 120
        },
        Map.put(headers, "x-geared-time", "#{DateTime.to_unix(start)}")
      )

      prompt =
        SeedSession.log(start, "claude_code.user_prompt", ids ++ [attr.("prompt_length", 120)])

      store!([logs.(team, [prompt | requests ++ tools])])

      Ingest.hook(
        %{"session_id" => id, "hook_event_name" => "Stop", "prompt_id" => id},
        Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at.(minutes))}")
      )
    end

    who =
      for {team, person} <- [
            {"platform", "ana"},
            {"growth", "marco"},
            {"mobile", "hana"},
            {"data", "eli"}
          ],
          Map.has_key?(teams, team),
          do: {team, person}

    reads = fn count, bytes -> for m <- 1..count, do: {"Read", bytes, m, %{}} end

    day_start = fn day, hour ->
      now
      |> DateTime.add(-day * 86_400)
      |> Map.merge(%{hour: hour, minute: 0, second: 0, microsecond: {0, 6}})
    end

    # End the last short session at the same cutoff as the pull request snapshot.
    for k <- 1..20 do
      minutes = 9
      start = if k == 1, do: DateTime.add(snapshot, -minutes, :minute), else: day_start.(k, 9)

      savings_session.(
        Enum.at(who, rem(k, length(who))),
        "demo-small-#{k}",
        start,
        3,
        minutes,
        %{
          output: 3_000,
          context: &(30_000 + &1 * 4_000),
          tools: reads.(4, 3_000)
        }
      )
    end

    for k <- 1..4 do
      savings_session.(
        Enum.at(who, rem(k, length(who))),
        "demo-long-#{k}",
        day_start.(k * 5, 8),
        300,
        300,
        %{
          output: 800,
          context: &(40_000 + &1 * 1_800),
          tools: reads.(30, 5_000)
        }
      )
    end

    for k <- 1..8 do
      savings_session.(
        {"data", Enum.at(~w(eli fatima hugo), rem(k, 3))},
        "demo-skill-#{k}",
        day_start.(k * 3, 10),
        60,
        90,
        %{
          output: 1_200,
          context: &(50_000 + &1 * 1_500),
          tools: [
            {"Skill", 38, 2, %{"skill_name" => "data-platform-runbook"}} | reads.(10, 4_000)
          ]
        }
      )

      Ingest.hook(
        %{
          "session_id" => "demo-skill-#{k}",
          "hook_event_name" => "SessionStart",
          "geared_config" => %{"skills" => [installed_skill.("data-platform-runbook", "project")]}
        },
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-team" => "data",
          "x-geared-time" => "#{DateTime.to_unix(day_start.(k * 3, 10))}"
        }
      )
    end

    for k <- 1..8 do
      savings_session.(
        {"platform", Enum.at(~w(ana bruno emma), rem(k, 3))},
        "demo-grafana-#{k}",
        day_start.(k * 3, 14),
        60,
        90,
        %{
          output: 1_200,
          context: &(50_000 + &1 * 1_500),
          tools: for(m <- [10, 25, 40, 55], do: {"mcp__grafana__query_range", 120_000, m, %{}})
        }
      )
    end

    :ok
  end

  defp hook(body, headers), do: Ingest.prepare_hook(body, headers, %{})

  defp store!(items) do
    items = items |> List.flatten() |> Enum.reject(&is_nil/1)
    {^items, [], []} = Ingest.store_batch(items)
    :ok
  end
end
