# Synthetic demo data: 4 teams, 22 people and 28 days of Claude Code,
# Codex and Cursor sessions, sent through the same ingest paths as real data
# (OpenTelemetry and agent hooks), plus GitHub pull request rows, paid
# seats, three changes for the changes page, direct pushes and production
# deployments for acme/api and acme/web.
#
# About 15% of the sessions are autonomous (claude -p, codex exec). ana runs
# 4 to 6 sessions in parallel. marco often works in the evening and on
# weekends, and has some days with more than 10 agent hours. felix, iris,
# jun and omar stopped two weeks ago. A seat is idle only after 30 days
# without use, so their seats still count as active.
#
# Every number here is made up. Use a separate database:
#
#     GEARED_DEV_DB=geared_demo mix ecto.create
#     GEARED_DEV_DB=geared_demo mix ecto.migrate
#     GEARED_DEV_DB=geared_demo mix run priv/repo/demo_seeds.exs

alias Geared.{Ingest, Repo, Seats}
import Ecto.Query
alias Geared.Outcomes.{Deployment, Deployments, DirectDelivery, PullRequest}

:rand.seed(:exsss, {7, 11, 2026})

teams = %{
  "platform" => {~w(ana bruno chen dara emma felix), ["acme/api", "acme/infra"]},
  "data" => {~w(eli fatima gus hugo iris), ["acme/pipelines", "acme/warehouse"]},
  "mobile" => {~w(hana ivo jun kai lena), ["acme/app"]},
  "growth" => {~w(marco nina omar priya quinn rui), ["acme/web", "acme/experiments"]}
}

# How often each person starts a session on a weekday: some daily, some
# rare, and a few who barely started.
usage = %{
  "ana" => 0.9, "bruno" => 0.7, "chen" => 0.5, "dara" => 0.2, "emma" => 0.8, "felix" => 0.1,
  "eli" => 0.8, "fatima" => 0.6, "gus" => 0.3, "hugo" => 0.65, "iris" => 0.05,
  "hana" => 0.85, "ivo" => 0.4, "jun" => 0.15, "kai" => 0.7, "lena" => 0.5,
  "marco" => 0.95, "nina" => 0.6, "omar" => 0.35, "priya" => 0.75, "quinn" => 0.25, "rui" => 0.55
}

attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => to_string(v)}} end
nanos = fn t -> "#{DateTime.to_unix(t, :nanosecond)}" end
uniform = fn a, b -> a + :rand.uniform() * (b - a) end
hex = fn n -> for(_ <- 1..n, into: "", do: Integer.to_string(:rand.uniform(16) - 1, 16)) |> String.downcase() end
uuid = fn -> "#{hex.(8)}-#{hex.(4)}-4#{hex.(3)}-8#{hex.(3)}-#{hex.(12)}" end

logs = fn team, records ->
  Ingest.ingest("logs", %{
    "resourceLogs" => [
      %{"resource" => %{"attributes" => [attr.("team.name", team)]}, "scopeLogs" => [%{"logRecords" => records}]}
    ]
  })
end

metric = fn team, name, at, value, attrs ->
  Ingest.ingest("metrics", %{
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
                  "dataPoints" => [%{"timeUnixNano" => nanos.(at), "asDouble" => value, "attributes" => attrs}]
                }
              }
            ]
          }
        ]
      }
    ]
  })
end

now = DateTime.utc_now()
pr_number = :counters.new(1, [])
stopped = ~w(felix iris jun omar)

{:ok, _} = Seats.save(%{"claude_code" => "20", "codex" => "22", "cursor" => "4"})

# Cursor sends hooks only, with the person on each row.
for {person, team} <- [{"lena", "mobile"}, {"omar", "growth"}, {"nina", "growth"}],
    day <- 28..1//-1,
    Date.day_of_week(Date.add(DateTime.to_date(now), -day)) <= 5,
    not (person in stopped and day <= 14),
    :rand.uniform() < 0.5 do
  start = DateTime.new!(Date.add(DateTime.to_date(now), -day), ~T[10:00:00]) |> DateTime.add(trunc(uniform.(0, 6) * 3600))
  id = uuid.()
  headers = %{"x-geared-agent" => "cursor", "x-geared-team" => team}

  for {event, offset} <- [{"beforeSubmitPrompt", 0}, {"stop", 900}, {"beforeSubmitPrompt", 1200}, {"stop", 2400}] do
    Ingest.hook(
      %{"conversation_id" => id, "hook_event_name" => event, "user_email" => "#{person}@acme.dev", "prompt_length" => 60},
      Map.put(headers, "x-geared-time", "#{DateTime.to_unix(start) + offset}")
    )
  end
end

# Changes for the changes page, with an effect in the data after each one.
# Platform moves to Sonnet only and pays half per request. Growth starts to
# use a review skill and opens more pull requests. The CI change has no
# effect, so it shows the overlap warning on the review skill change.
change_at = fn days_ago -> DateTime.new!(Date.add(DateTime.to_date(now), -days_ago), ~T[09:00:00]) end
model_switch = change_at.(12)
review_skill = change_at.(6)

changes = [
  {model_switch, "Default model is Sonnet 5.5", "platform", nil,
   "Opus stays available with /model. The change lowers the price of each request."},
  {review_skill, "Growth uses the review skill", "growth", nil, nil},
  {change_at.(9), "New CI runners", "growth", "acme/web", "Same checks, faster machines."}
]

since_change? = fn team, change_team, start, at -> team == change_team and DateTime.compare(start, at) != :lt end

# The skills of each team in `.claude/skills` of its repositories, with the
# percent of Claude Code sessions that run each one. Growth adds pr-review
# with the review skill change. legacy-release and ios-build are installed
# and never run. Each person also has some personal skills in
# `~/.claude/skills`. The choices come from the person and the session ID
# (`:erlang.phash2/2`), so the random numbers of the rest of the seed do not
# change.
project_skills = fn team, start ->
  case team do
    "platform" -> [{"deploy", 25}, {"incident-runbook", 6}, {"terraform-plan", 12}, {"legacy-release", 0}]
    "data" -> [{"dbt-models", 20}, {"backfill", 8}]
    "mobile" -> [{"release-notes", 15}, {"ios-build", 0}]
    "growth" -> [{"experiment-setup", 10}] ++ if(since_change?.(team, "growth", start, review_skill), do: [{"pr-review", 70}], else: [])
  end
end

personal_skills = fn person ->
  for s <- ~w(elixir phoenix ecto humanizer git-hygiene sql-explain), :erlang.phash2({person, s}, 100) < 45, do: s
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
  %{"name" => name, "scope" => scope, "description_bytes" => description, "body_bytes" => body}
end

# Review, verification and issue facts of a synthetic pull request. Agent
# and human pull requests get different odds, so the baseline shows a gap.
signals = fn kind, state, opened, merged_at, team ->
  odds =
    if kind == "agent",
      do: %{tests: 0.55, ci: 0.3, stamp: 0.45, revert: 0.05, checks: 0.08, changes: 0.3},
      else: %{tests: 0.7, ci: 0.18, stamp: 0.25, revert: 0.02, checks: 0.04, changes: 0.22}

  reviews = Enum.random([0, 1, 1, 2, 3])
  merged? = state == "merged"
  reverted = DateTime.add(merged_at, trunc(uniform.(4, 96) * 3600))

  %{
    reviews: reviews,
    reviewers: Enum.take(~w(ana marco hana eli), min(reviews, 2)),
    first_review_at: if(reviews > 0, do: DateTime.add(opened, trunc(uniform.(0.2, 20) * 3600))),
    changes_requested: if(reviews > 0 and :rand.uniform() < odds.changes, do: 1, else: 0),
    test_files: :rand.uniform() < odds.tests,
    ci_failed: :rand.uniform() < odds.ci,
    rubber_stamp: if(reviews > 0, do: :rand.uniform() < odds.stamp),
    merge_checks: if(merged?, do: if(:rand.uniform() < odds.checks, do: "failure", else: "success")),
    reverted_at:
      if(merged? and DateTime.compare(reverted, now) == :lt and :rand.uniform() < odds.revert,
        do: reverted
      ),
    issue_keys:
      if(:rand.uniform() < 0.7,
        do: ["#{team |> String.slice(0, 4) |> String.upcase()}-#{Enum.random(100..130)}"],
        else: []
      )
  }
end

# Survival on the merge day, and again after 7 days when the merge is old
# enough, for the survival rows of the baseline.
survive = fn
  %PullRequest{state: "merged", surviving_lines: lines, merged_at: merged_at} = pr ->
    ages = if DateTime.diff(now, merged_at) > 7 * 86_400, do: [0, 7], else: [0]

    for age <- ages do
      Repo.insert_all("pull_request_survival", [
        %{
          pull_request_id: pr.id,
          age_days: age,
          surviving_lines: if(age == 0, do: div(pr.additions + lines, 2), else: lines),
          checked_at: DateTime.truncate(now, :second)
        }
      ])
    end

  _pr ->
    :ok
end

for {team, {people, repos}} <- teams, person <- people, day <- 28..1//-1 do
  date = Date.add(DateTime.to_date(now), -day)
  weekday = Date.day_of_week(date)
  # marco also works on weekends.
  workday = weekday <= 5 or (person == "marco" and :rand.uniform() < 0.5)

  if workday and :rand.uniform() < usage[person] and not (person in stopped and day <= 14) do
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
      # marco starts some sessions in the evening.
      start_hour =
        cond do
          long -> 8.0
          person == "marco" and :rand.uniform() < 0.3 -> uniform.(19.5, 22.0)
          true -> uniform.(8.5, max(8.5, 18 - hours))
        end

      start = DateTime.new!(date, ~T[00:00:00]) |> DateTime.add(trunc(start_hour * 3600))
      finish = DateTime.add(start, trunc(hours * 3600))
      human = hours * uniform.(0.08, 0.35)
      session_key = if agent == "codex", do: "conversation.id", else: "session.id"

      # The mode markers of the real captures: claude -p sends query_source
      # sdk, and codex exec sends originator codex_exec.
      mode =
        cond do
          agent == "claude_code" and autonomous -> attr.("query_source", "sdk")
          agent == "claude_code" -> attr.("query_source", "repl_main_thread")
          autonomous -> attr.("originator", "codex_exec")
          true -> attr.("originator", "codex-tui")
        end

      ids = [attr.(session_key, id), attr.("user.email", email)]

      switched? = since_change?.(team, "platform", start, model_switch)
      price = if switched?, do: 0.5, else: 1.0
      models = if switched?, do: ["claude-sonnet-5-5"], else: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"]

      requests =
        for i <- 1..max(2, trunc(hours * 6)) do
          at = DateTime.add(start, trunc(i / max(2, hours * 6) * hours * 3600))

          if agent == "claude_code" do
            %{
              "timeUnixNano" => nanos.(at),
              "body" => %{"stringValue" => "claude_code.api_request"},
              "attributes" =>
                ids ++
                  [
                    mode,
                    attr.("request_id", "#{id}-#{i}"),
                    attr.("model", Enum.random(models)),
                    attr.("cost_usd", Float.round(uniform.(0.05, 0.9) * (1 + hours / 3) * price, 4)),
                    attr.("input_tokens", trunc(uniform.(10, 400))),
                    attr.("output_tokens", trunc(uniform.(200, 3000))),
                    attr.("cache_read_tokens", trunc(uniform.(20_000, 180_000) * (1 + hours / 2))),
                    attr.("cache_creation_tokens", trunc(uniform.(500, 6000)))
                  ]
            }
          else
            # Codex counts cached tokens inside the input tokens.
            input = trunc(uniform.(20_000, 120_000))

            %{
              "timeUnixNano" => nanos.(at),
              "body" => %{"stringValue" => "codex.sse_event"},
              "attributes" =>
                ids ++
                  [
                    mode,
                    attr.("event.kind", "response.completed"),
                    attr.("model", "gpt-5.6-terra"),
                    attr.("input_token_count", input),
                    attr.("cached_token_count", min(trunc(uniform.(15_000, 100_000)), input)),
                    attr.("output_token_count", trunc(uniform.(300, 4000)))
                  ]
            }
          end
        end

      tools =
        for i <- 1..trunc(hours * 12) do
          {tool, fail} =
            Enum.random([
              {"Bash", 0.04},
              {"Read", 0.01},
              {"Read", 0.01},
              {"Edit", 0.03},
              {"WebFetch", 0.14},
              {"Grep", 0.0},
              {"mcp__claude-in-chrome__browser_batch", 0.02}
            ])

          bytes =
            case tool do
              "Read" -> trunc(uniform.(4_000, 60_000))
              "Bash" -> trunc(uniform.(200, 8_000))
              "WebFetch" -> trunc(uniform.(6_000, 40_000))
              "mcp__claude-in-chrome__browser_batch" -> trunc(uniform.(20_000, 90_000))
              "Grep" -> trunc(uniform.(300, 5_000))
              _ -> trunc(uniform.(100, 1_500))
            end
          command = Enum.random(["mix test", "git status", "mix format", "npm test", "ls"])
          failed = :rand.uniform() <= fail

          # Claude Code sends an error category with a failed call. Codex
          # sends none.
          error_type =
            if failed and agent == "claude_code" do
              case tool do
                "Bash" -> "ShellError"
                "Read" -> Enum.random(["Error:ENOENT", "Error:EISDIR"])
                "Edit" -> Enum.random(["InputValidationError", "Error:ENOENT"])
                "WebFetch" -> Enum.random(["AxiosError", "AbortError", "Error:ETIMEDOUT"])
                _ -> "McpError"
              end
            end

          %{
            "timeUnixNano" => nanos.(DateTime.add(start, i * 300)),
            "body" => %{"stringValue" => "#{agent}.tool_result"},
            "attributes" =>
              ids ++
                [
                  attr.("tool_name", tool),
                  attr.("tool_use_id", "#{id}-t#{i}"),
                  attr.("success", not failed),
                  attr.("tool_result_size_bytes", bytes),
                  attr.("tool_parameters", Jason.encode!(%{"full_command" => command}))
                ] ++ if(error_type, do: [attr.("error_type", error_type)], else: [])
          }
        end

      # The time of the typed prompt i of the session.
      prompt_at = fn i -> DateTime.add(start, trunc(i / (hours * 3 + 1) * hours * 3600)) end

      # People approve `mix test` by hand in some Claude Code sessions. As in
      # real captures, a decision comes in a turn: after the first prompt.
      prompts =
        for i <- 1..3, agent == "claude_code", not autonomous, :rand.uniform() < 0.3 do
          %{
            "timeUnixNano" => nanos.(DateTime.add(prompt_at.(1), i * 60)),
            "body" => %{"stringValue" => "claude_code.tool_decision"},
            "attributes" =>
              ids ++
                [
                  attr.("tool_name", "Bash"),
                  attr.("tool_use_id", "#{id}-t#{i}"),
                  attr.("decision", "accept"),
                  attr.("source", "user_temporary")
                ]
          }
        end

      # The hook sends the time when each of these prompts opens, 5 to 55 s
      # before the decision. One prompt in five has no open, as from a
      # machine without the hook.
      for %{"timeUnixNano" => t} <- prompts, :erlang.phash2({id, t}, 5) > 0 do
        opened = div(String.to_integer(t), 1_000_000) - 1000 * (5 + :erlang.phash2({id, t, :wait}, 51))

        Ingest.hook(
          %{"session_id" => id, "hook_event_name" => "PermissionRequest", "tool_name" => "Bash"},
          %{"x-geared-agent" => "claude_code", "x-geared-team" => team, "x-geared-time" => "#{opened}"}
        )
      end

      # People type prompts in interactive sessions. Some are short pushes
      # such as "continue".
      typed =
        for i <- 1..max(1, trunc(hours * 3)), not autonomous do
          %{
            "timeUnixNano" => nanos.(prompt_at.(i)),
            "body" => %{"stringValue" => "#{agent}.user_prompt"},
            "attributes" =>
              ids ++ [attr.("prompt_length", if(:rand.uniform() < 0.25, do: 8, else: trunc(uniform.(40, 600))))]
          }
        end

      # Some Claude Code sessions run a personal skill with the Skill tool.
      # Claude Code returns a short line as the tool result, not the skill
      # text, so the result has 20 to 40 bytes.
      skills =
        for name <- ~w(elixir phoenix ecto humanizer),
            agent == "claude_code",
            :rand.uniform() < 0.15,
            name in personal_skills.(person) do
          %{
            "timeUnixNano" => nanos.(DateTime.add(start, 120)),
            "body" => %{"stringValue" => "claude_code.tool_result"},
            "attributes" =>
              ids ++
                [
                  attr.("tool_name", "Skill"),
                  attr.("tool_use_id", "#{id}-skill-#{name}"),
                  attr.("success", true),
                  attr.("tool_result_size_bytes", trunc(byte_size("Launching skill: #{name}") * uniform.(0.9, 1.1))),
                  attr.("tool_parameters", Jason.encode!(%{"skill_name" => name}))
                ]
          }
        end

      # Claude Code reports each run of a skill as `skill_activated`: the
      # Skill tool calls above, and the project skills of the team, which
      # people start with a slash command or Claude starts by itself.
      activations =
        for skill <- skills ++ for({s, odds} <- project_skills.(team, start), agent == "claude_code", :erlang.phash2({id, s}, 100) < odds, do: s) do
          {name, trigger} =
            case skill do
              %{"attributes" => attrs} -> {Enum.find_value(attrs, &(&1["key"] == "tool_parameters" && Jason.decode!(&1["value"]["stringValue"])["skill_name"])), "claude-proactive"}
              name -> {name, if(:erlang.phash2({id, name, :slash}, 2) == 0, do: "user-slash", else: "claude-proactive")}
            end

          %{
            "timeUnixNano" => nanos.(DateTime.add(start, 120 + :erlang.phash2({id, name}, 600))),
            "body" => %{"stringValue" => "claude_code.skill_activated"},
            "attributes" => ids ++ [attr.("skill.name", name), attr.("invocation_trigger", trigger)]
          }
        end

      # About 40% of the interactive Claude Code sessions start subagents,
      # which take 20 to 40% of the cost of the session. Every session has
      # overhead requests: a session title and prompt suggestions. The
      # choices come from the session ID, so the random numbers of the rest
      # of the seed do not change.
      main_cost =
        for r <- requests, a <- r["attributes"], a["key"] == "cost_usd", reduce: 0.0 do
          sum -> sum + elem(Float.parse(a["value"]["stringValue"]), 0)
        end

      runs =
        if agent == "claude_code" and not autonomous and :erlang.phash2({id, :subagents}, 100) < 40 do
          share = 0.2 + :erlang.phash2({id, :share}, 21) / 100
          count = 1 + :erlang.phash2({id, :runs}, 3)

          for run <- 1..count do
            type = Enum.at(["Explore", "general-purpose", "Plan"], :erlang.phash2({id, run}, 3))
            agent_id = "a" <> (:crypto.hash(:md5, "#{id}-#{run}") |> Base.encode16(case: :lower) |> binary_part(0, 16))
            {agent_id, type, run, main_cost * share / (1 - share) / count}
          end
        else
          []
        end

      subagents =
        for {agent_id, type, run, cost} <- runs, i <- 1..5 do
          %{
            "timeUnixNano" => nanos.(DateTime.add(start, run * 600 + i * 20)),
            "body" => %{"stringValue" => "claude_code.api_request"},
            "attributes" =>
              ids ++
                [
                  attr.("query_source", "agent:builtin:#{type}"),
                  attr.("agent_id", agent_id),
                  attr.("agent.name", type),
                  attr.("request_id", "#{id}-#{agent_id}-#{i}"),
                  attr.("model", "claude-opus-5-5"),
                  attr.("cost_usd", Float.round(cost / 5, 6)),
                  attr.("input_tokens", 2),
                  attr.("output_tokens", 400),
                  attr.("cache_read_tokens", 47_000),
                  attr.("cache_creation_tokens", 5_000)
                ]
          }
        end

      overhead =
        for {source, i} <- Enum.with_index(["generate_session_title" | List.duplicate("prompt_suggestion", length(typed))]),
            agent == "claude_code" do
          %{
            "timeUnixNano" => nanos.(DateTime.add(start, 30 + i * 900)),
            "body" => %{"stringValue" => "claude_code.api_request"},
            "attributes" =>
              ids ++
                [
                  attr.("query_source", source),
                  attr.("request_id", "#{id}-o#{i}"),
                  attr.("model", if(i == 0, do: "claude-haiku-5-5", else: "claude-opus-5-5")),
                  attr.("cost_usd", if(i == 0, do: 0.00014, else: 0.017))
                ]
          }
        end

      logs.(team, requests ++ tools ++ prompts ++ typed ++ skills ++ activations ++ subagents ++ overhead)

      # The Geared client sends the names and lengths of the installed
      # skills at the start of each Claude Code session.
      if agent == "claude_code" do
        installed =
          Enum.map(project_skills.(team, start), &installed_skill.(elem(&1, 0), "project")) ++
            Enum.map(personal_skills.(person), &installed_skill.(&1, "personal"))

        # The MCP servers, rule counts and start repository come from a hash,
        # not a random draw, so the rest of the data stays the same.
        servers = if :erlang.phash2(person, 3) == 0, do: ["github", "linear"], else: ["github"]

        Ingest.hook(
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
            "x-geared-repo" => "github.com/#{Enum.at(repos, :erlang.phash2(id, length(repos)))}",
            "x-geared-time" => "#{DateTime.to_unix(start)}"
          }
        )
      end

      for {agent_id, type, run, _cost} <- runs do
        Ingest.hook(
          %{"session_id" => id, "hook_event_name" => "SubagentStart", "agent_id" => agent_id, "agent_type" => type},
          %{"x-geared-agent" => "claude_code", "x-geared-team" => team, "x-geared-time" => "#{DateTime.to_unix(DateTime.add(start, run * 600))}"}
        )
      end

      # The Claude Code hook sends the fixed features of each typed prompt
      # and a Stop after each turn (see "Turn classes" in the README). The
      # share of relay prompts differs from person to person, from 0% to 50%.
      if agent == "claude_code" and not autonomous do
        headers = %{"x-geared-agent" => "claude_code", "x-geared-team" => team}
        relay = :erlang.phash2(person, 100) / 200
        step = hours * 3600 / (hours * 3 + 1)

        Enum.reduce(1..max(1, trunc(hours * 3)), false, fn i, question ->
          at = DateTime.add(start, trunc(i * step))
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
                  %{"own_length" => "1-19", "ack" => "none", "paste_ratio" => "high", "structure" => ["stack_trace"], "prompt_length" => 1400}
                ])

              r < relay + 0.08 ->
                %{"permission_mode" => "plan", "own_length" => "100-499", "ack" => "none", "prompt_length" => 300}

              true ->
                %{"own_length" => Enum.random(["20-99", "20-99", "100-499", "500-1999"]), "ack" => "none", "prompt_length" => 120}
            end

          Ingest.hook(
            Map.merge(
              %{
                "session_id" => id,
                "hook_event_name" => "UserPromptSubmit",
                "prompt_id" => "#{id}-p#{i}",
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

          Ingest.hook(
            %{
              "session_id" => id,
              "hook_event_name" => "Stop",
              "permission_mode" => "default",
              "background_tasks" => 0,
              "session_crons" => 0,
              "ended_with_question" => asks
            },
            Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at) + trunc(step * uniform.(0.3, 0.8))}")
          )

          asks
        end)
      end

      # Codex reports no human time, so its turns come from the hook.
      if agent == "codex" and not autonomous do
        for turn <- 1..max(1, trunc(hours * 2)) do
          ended = DateTime.add(start, trunc(turn / (hours * 2 + 1) * hours * 3600))
          headers = %{"x-geared-agent" => "codex", "x-geared-team" => team}

          Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, Map.put(headers, "x-geared-time", "#{DateTime.to_unix(ended)}"))

          Ingest.hook(
            %{"session_id" => id, "hook_event_name" => "UserPromptSubmit", "prompt_length" => 30},
            Map.put(headers, "x-geared-time", "#{DateTime.to_unix(ended) + trunc(uniform.(20, 600))}")
          )
        end
      end

      if agent == "claude_code" and not autonomous,
        do: metric.(team, "claude_code.active_time.total", finish, human * 3600, ids ++ [attr.("type", "user")])

      if agent == "claude_code" do
        metric.(team, "claude_code.active_time.total", finish, hours * 3600, ids ++ [attr.("type", "cli")])
      end

      # Commits and pull requests arrive through the hook.
      if :rand.uniform() < 0.6 do
        repo = Enum.random(repos)
        commits = Enum.random(1..4)

        made =
          for c <- 1..commits do
            sha = hex.(40)
            at = DateTime.add(start, trunc(c / (commits + 1) * hours * 3600))

            if agent == "claude_code",
              do: metric.(team, "claude_code.commit.count", at, 1.0, ids)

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
            checks: if(:rand.uniform() < 0.9, do: "success", else: "failure"),
            synced_at: DateTime.truncate(now, :second)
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
            %{"x-geared-agent" => agent, "x-geared-team" => team, "x-geared-time" => "#{DateTime.to_unix(finish)}"}
          )

          roll = :rand.uniform()
          state = cond do
            roll < 0.74 -> "merged"
            roll < 0.84 -> "closed"
            true -> "open"
          end

          merged_at = DateTime.add(finish, trunc(uniform.(2, 80) * 3600))
          additions = trunc(uniform.(15, 420))

          if state == "open" or DateTime.compare(merged_at, now) == :lt do
            %PullRequest{
              url: url,
              repo: repo,
              number: number,
              title: "Synthetic change #{number}",
              state: state,
              author: person,
              opened_at: finish,
              merged_at: if(state == "merged", do: merged_at),
              closed_at: if(state != "open", do: merged_at),
              additions: additions,
              deletions: trunc(additions * uniform.(0.05, 0.5)),
              changed_files: Enum.random(1..9),
              merge_commit_sha: if(state == "merged", do: hex.(40)),
              commit_shas: shas,
              commits_after_open: Enum.random([0, 0, 0, 1, 1, 2, 3]),
              surviving_lines: if(state == "merged", do: trunc(additions * uniform.(0.6, 1.0))),
              survival_checked_at: if(state == "merged", do: DateTime.truncate(now, :second)),
              synced_at: DateTime.truncate(now, :second)
            }
            |> struct!(signals.("agent", state, finish, merged_at, team))
            |> Repo.insert!()
            |> survive.()
          end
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
    merged_at = DateTime.add(opened, trunc(uniform.(3, 120) * 3600))
    additions = trunc(uniform.(10, 300))

    roll = :rand.uniform()
    state = cond do
      roll < 0.8 -> "merged"
      roll < 0.88 -> "closed"
      true -> "open"
    end

    if state == "open" or DateTime.compare(merged_at, now) == :lt do
      %PullRequest{
        url: "https://github.com/#{repo}/pull/#{number}",
        repo: repo,
        number: number,
        title: "Synthetic human change #{number}",
        state: state,
        author: Enum.random(people),
        author_kind: "human",
        opened_at: opened,
        merged_at: if(state == "merged", do: merged_at),
        closed_at: if(state != "open", do: merged_at),
        additions: additions,
        deletions: trunc(additions * uniform.(0.1, 0.6)),
        changed_files: Enum.random(1..7),
        commits_after_open: Enum.random([0, 0, 1, 1, 1, 2]),
        surviving_lines: if(state == "merged", do: trunc(additions * uniform.(0.7, 1.0))),
        survival_checked_at: if(state == "merged", do: DateTime.truncate(now, :second)),
        synced_at: DateTime.truncate(now, :second)
      }
      |> struct!(signals.("human", state, opened, merged_at, team))
      |> Repo.insert!()
      |> survive.()
    end
  end
end

# The seed stores the pull requests after their links, so their first
# links come here, as after a GitHub sync.
PullRequest |> Repo.all() |> Enum.map(& &1.url) |> Geared.Outcomes.refresh_first_links()

for {at, title, team, repo, note} <- changes do
  Repo.insert!(%Geared.Annotations.Annotation{at: DateTime.truncate(at, :second), title: title, team: team, repo: repo, note: note})
end

# Sessions for the savings estimates on the context page: small work on
# Opus, very long sessions, a large skill and a tool with large outputs.
# The values are fixed, so the random numbers above do not change. The
# context of each session grows at each request.
savings_session = fn {team, person}, id, start, n, minutes, opts ->
  model = "claude-opus-5-5"
  ids = [attr.("session.id", id), attr.("user.email", "#{person}@acme.dev")]
  at = fn minute -> DateTime.add(start, trunc(minute * 60)) end

  requests =
    for i <- 1..n do
      tokens = %{
        "input_tokens" => 300,
        "output_tokens" => opts.output,
        "cache_read_tokens" => opts.context.(i),
        "cache_creation_tokens" => 2_000
      }

      %{
        "timeUnixNano" => nanos.(at.(i * minutes / n)),
        "body" => %{"stringValue" => "claude_code.api_request"},
        "attributes" =>
          ids ++
            [
              attr.("request_id", "#{id}-#{i}"),
              attr.("model", model),
              attr.("cost_usd", Float.round(Geared.Activity.Prices.estimate(model, tokens), 6))
            ] ++ Enum.map(tokens, fn {k, v} -> attr.(k, v) end)
      }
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
              attr.("tool_parameters", Jason.encode!(params))
            ]
      }
    end

  logs.(team, requests ++ tools)
end

who = [{"platform", "ana"}, {"growth", "marco"}, {"mobile", "hana"}, {"data", "eli"}]
reads = fn count, bytes -> for m <- 1..count, do: {"Read", bytes, m, %{}} end
day_start = fn day, hour -> now |> DateTime.add(-day * 86_400) |> Map.merge(%{hour: hour, minute: 0, second: 0, microsecond: {0, 6}}) end

for k <- 1..20 do
  savings_session.(Enum.at(who, rem(k, 4)), "demo-small-#{k}", day_start.(k, 9), 3, 9, %{
    output: 3_000,
    context: &(30_000 + &1 * 4_000),
    tools: reads.(4, 3_000)
  })
end

for k <- 1..4 do
  savings_session.(Enum.at(who, rem(k, 4)), "demo-long-#{k}", day_start.(k * 5, 8), 300, 300, %{
    output: 800,
    context: &(40_000 + &1 * 1_800),
    tools: reads.(30, 5_000)
  })
end

for k <- 1..8 do
  savings_session.({"data", Enum.at(~w(eli fatima hugo), rem(k, 3))}, "demo-skill-#{k}", day_start.(k * 3, 10), 60, 90, %{
    output: 1_200,
    context: &(50_000 + &1 * 1_500),
    tools: [{"Skill", 38, 2, %{"skill_name" => "data-platform-runbook"}} | reads.(10, 4_000)]
  })

  Ingest.hook(
    %{
      "session_id" => "demo-skill-#{k}",
      "hook_event_name" => "SessionStart",
      "geared_config" => %{"skills" => [installed_skill.("data-platform-runbook", "project")]}
    },
    %{"x-geared-agent" => "claude_code", "x-geared-team" => "data", "x-geared-time" => "#{DateTime.to_unix(day_start.(k * 3, 10))}"}
  )
end

for k <- 1..8 do
  savings_session.({"platform", Enum.at(~w(ana bruno emma), rem(k, 3))}, "demo-grafana-#{k}", day_start.(k * 3, 14), 60, 90, %{
    output: 1_200,
    context: &(50_000 + &1 * 1_500),
    tools: for(m <- [10, 25, 40, 55], do: {"mcp__grafana__query_range", 120_000, m, %{}})
  })
end


# Production deployments for two repositories. The default branch is one
# line of the deliveries in time order. Each day, a deployment ships the
# newest delivery. acme/api has one failed deployment and one revert of a
# direct push. acme/web has one rollback to the SHA of the deployment before.
iso = &DateTime.to_iso8601/1

for {repo, failed, rollback} <- [{"acme/api", 6, nil}, {"acme/web", nil, 5}] do
  deliveries =
    Repo.all(
      from p in PullRequest,
        where: p.repo == ^repo and p.state == "merged" and not is_nil(p.merge_commit_sha),
        select: {p.merge_commit_sha, p.merged_at}
    ) ++
      Repo.all(from d in DirectDelivery, where: d.repo == ^repo, select: {d.sha, d.committed_at})

  deliveries = Enum.sort_by(deliveries, &elem(&1, 1), DateTime)

  {branch, _} =
    Enum.map_reduce(deliveries, [], fn {sha, at}, parents ->
      {%{
         "sha" => sha,
         "parents" => Enum.map(parents, &%{"sha" => &1}),
         "commit" => %{"message" => "change", "committer" => %{"date" => iso.(at)}}
       }, [sha]}
    end)

  # A revert of the oldest direct push of acme/api, 2 days after it.
  branch =
    case {repo, Repo.one(from d in DirectDelivery, where: d.repo == ^repo, order_by: d.committed_at, limit: 1)} do
      {"acme/api", %DirectDelivery{} = d} ->
        [
          %{
            "sha" => hex.(40),
            "parents" => [],
            "commit" => %{
              "message" => "Revert \"change\"\n\nThis reverts commit #{d.sha}.",
              "committer" => %{"date" => iso.(DateTime.add(d.committed_at, 2 * 86_400))}
            }
          }
          | branch
        ]

      _ ->
        branch
    end

  Deployments.put_reverts(repo, branch)

  deploys =
    for day <- 27..0//-1,
        at = now |> DateTime.add(-day * 86_400) |> DateTime.truncate(:second),
        {sha, _} = deliveries |> Enum.filter(&(DateTime.compare(elem(&1, 1), at) == :lt)) |> List.last() || {nil, nil},
        sha do
      {at, sha}
    end
    |> Enum.dedup_by(&elem(&1, 1))
    |> Enum.with_index()

  # The deployment at index `failed` fails. A rollback to the SHA before
  # follows the deployment at index `rollback`.
  {_, rows} =
    Enum.reduce(deploys, {nil, []}, fn {{at, sha}, i}, {previous, rows} ->
      failed = i == failed
      row = %{sha: sha, created_at: at, state: if(failed, do: "failure", else: "success"), succeeded_at: if(not failed, do: DateTime.add(at, 300))}

      rows =
        if i == rollback and previous,
          do: [%{row | sha: previous, created_at: DateTime.add(at, 3600), succeeded_at: DateTime.add(at, 3900)}, row | rows],
          else: [row | rows]

      {if(failed, do: previous, else: sha), rows}
    end)

  rows
  |> Enum.reverse()
  |> Enum.with_index(1)
  |> Enum.each(fn {row, i} ->
    Repo.insert!(
      struct(
        Deployment,
        Map.merge(row, %{
          repo: repo,
          github_id: i,
          environment: "production",
          synced_at: DateTime.truncate(now, :second)
        })
      )
    )
  end)

  Deployments.put_links(repo, branch)
end

IO.puts("Seeded synthetic demo data.")
