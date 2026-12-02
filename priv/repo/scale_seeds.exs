# Synthetic data at company scale, to measure the pages: by default 200
# people in 15 teams, 180 days, 3 to 8 sessions for each person on each
# working day. The sessions have the shape of the demo sessions
# (`demo_seeds.exs`), with 15% autonomous sessions, plus the hook rows that
# an installed Geared client sends: a configuration fingerprint at the
# start of each session, the sizes of each tool call, and the end and the
# next prompt of each turn of an interactive session. The seed also adds
# three changes and direct pushes.
#
# OpenTelemetry goes through `Geared.Ingest.ingest/2`, the same path as
# real data. Hook rows come from `Geared.Ingest.Hook.rows/2`, but the seed
# sets their time: `Geared.Ingest.hook/2` gives the current time to an
# event that is older than 30 days.
#
# Use a separate database:
#
#     GEARED_DEV_DB=geared_scale mix ecto.create
#     GEARED_DEV_DB=geared_scale mix ecto.migrate
#     GEARED_DEV_DB=geared_scale mix run priv/repo/scale_seeds.exs
#
# Change the size with GEARED_SEED_PEOPLE, GEARED_SEED_TEAMS and
# GEARED_SEED_DAYS.

alias Geared.{Activity, Ingest, Repo}
alias Geared.Activity.Event
alias Geared.Ingest.Hook
alias Geared.Outcomes.{DirectDelivery, PullRequest}

Logger.configure(level: :warning)

env_int = fn name, default -> String.to_integer(System.get_env(name, "#{default}")) end
people_count = env_int.("GEARED_SEED_PEOPLE", 200)
team_count = env_int.("GEARED_SEED_TEAMS", 15)
days = env_int.("GEARED_SEED_DAYS", 180)

team_names =
  ~w(platform data mobile growth payments search identity billing infra
     security support ml web devex analytics core ads checkout maps)

teams =
  for t <- 0..(team_count - 1) do
    name = Enum.at(team_names, t, "team#{t}")
    {name, ["acme/#{name}-api", "acme/#{name}-web"]}
  end

people =
  for i <- 1..people_count do
    {team, repos} = Enum.at(teams, rem(i - 1, team_count))
    {i, "person#{String.pad_leading("#{i}", 3, "0")}", team, repos}
  end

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

# The rows of one hook call at the time `at`. A key that has the time in
# milliseconds gets the time `at` too, else turns of one session collide.
hook_rows = fn body, headers, at ->
  at = DateTime.add(at, 0, :microsecond)

  for row <- Hook.rows(body, Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at)}")) do
    old = "#{DateTime.to_unix(row.time, :millisecond)}"
    %{row | time: at, source_key: String.replace(row.source_key, old, "#{DateTime.to_unix(at, :millisecond)}")}
  end
end

# The hook rows of a recent event are the rows of `Hook.rows/2`, unchanged.
recent = DateTime.utc_now() |> DateTime.add(-3600) |> DateTime.truncate(:second)
sample = {%{"session_id" => "s", "hook_event_name" => "Stop"}, %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(recent)}"}}
true = hook_rows.(elem(sample, 0), elem(sample, 1), recent) == Hook.rows(elem(sample, 0), elem(sample, 1))

now = DateTime.utc_now()
pr_number = :counters.new(1, [])

signals = fn kind, opened, team ->
  odds =
    if kind == "agent",
      do: %{tests: 0.55, ci: 0.3, stamp: 0.45, changes: 0.3},
      else: %{tests: 0.7, ci: 0.18, stamp: 0.25, changes: 0.22}

  reviews = Enum.random([0, 1, 1, 2, 3])

  %{
    reviews: reviews,
    reviewers: Enum.take(~w(person001 person002 person003 person004), min(reviews, 2)),
    first_review_at: if(reviews > 0, do: DateTime.add(opened, trunc(uniform.(0.2, 20) * 3600))),
    changes_requested: if(reviews > 0 and :rand.uniform() < odds.changes, do: 1, else: 0),
    test_files: :rand.uniform() < odds.tests,
    ci_failed: :rand.uniform() < odds.ci,
    rubber_stamp: if(reviews > 0, do: :rand.uniform() < odds.stamp),
    issue_keys:
      if(:rand.uniform() < 0.7,
        do: ["#{team |> String.slice(0, 4) |> String.upcase()}-#{Enum.random(100..400)}"],
        else: []
      )
  }
end

# A few configurations for each team, changed every 30 days. The MCP
# servers, plugins and rule counts come from the same seed, so they add no
# random draw and the rest of the data stays the same.
config = fn team, day, variant ->
  seed = :erlang.phash2({team, div(day, 30), variant})
  h = fn part -> :crypto.hash(:sha256, "#{seed}#{part}") |> Base.encode16(case: :lower) |> binary_part(0, 16) end
  servers = Enum.take(["github", "linear", "sentry"], 1 + rem(seed, 3))

  %{
    "CLAUDE.md" => h.("claude"),
    "AGENTS.md" => h.("agents"),
    "skills" => h.("skills"),
    "mcp_servers" => Enum.map(servers, &%{"name" => &1, "scope" => "project"}),
    "plugins" => if(rem(seed, 2) == 0, do: ["review-kit@tools"], else: []),
    "rules" => %{"allow" => 5 + rem(seed, 40), "deny" => rem(seed, 3)}
  }
end

# Only Claude Code sends the toolset (src/lib.rs of geared-team/geared-cli).
toolset_of = fn config, "claude_code" -> config
  config, _agent -> Map.drop(config, ~w(mcp_servers plugins rules))
end

session = fn person, team, repos, date, day ->
  id = uuid.()
  agent = if :rand.uniform() < 0.8, do: "claude_code", else: "codex"
  autonomous = :rand.uniform() < 0.15

  # The mode markers of the real captures, as in the demo.
  mode =
    cond do
      agent == "claude_code" and autonomous -> attr.("query_source", "sdk")
      agent == "claude_code" -> attr.("query_source", "repl_main_thread")
      autonomous -> attr.("originator", "codex_exec")
      true -> attr.("originator", "codex-tui")
    end

  email = "#{person}@acme.dev"
  start = date |> DateTime.add(-(trunc(uniform.(0, 9)) * 3600)) |> DateTime.truncate(:second)
  hours = uniform.(0.3, 6.0)
  finish = DateTime.add(start, trunc(hours * 3600))
  human = hours * uniform.(0.08, 0.35)
  session_key = if agent == "codex", do: "conversation.id", else: "session.id"
  ids = [attr.(session_key, id), attr.("user.email", email)]
  headers = %{"x-geared-agent" => agent, "x-geared-team" => team}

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
                attr.("model", Enum.random(["claude-opus-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"])),
                attr.("cost_usd", Float.round(uniform.(0.05, 0.9) * (1 + hours / 3), 4)),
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

  calls =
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

      {i, tool, fail, bytes, Enum.random(["mix test", "git status", "mix format", "npm test", "ls"])}
    end

  tools =
    for {i, tool, fail, bytes, command} <- calls do
      %{
        "timeUnixNano" => nanos.(DateTime.add(start, i * 300)),
        "body" => %{"stringValue" => "#{agent}.tool_result"},
        "attributes" =>
          ids ++
            [
              attr.("tool_name", tool),
              attr.("tool_use_id", "#{id}-t#{i}"),
              attr.("success", :rand.uniform() > fail),
              attr.("tool_result_size_bytes", bytes),
              attr.("tool_parameters", Jason.encode!(%{"full_command" => command}))
            ]
      }
    end

  decided = for i <- 1..3, agent == "claude_code", not autonomous, :rand.uniform() < 0.3, do: i

  skills =
    for {name, size} <- [{"elixir", 9_000}, {"phoenix", 14_000}, {"ecto", 11_000}, {"humanizer", 6_000}],
        agent == "claude_code",
        :rand.uniform() < 0.15 do
      %{
        "timeUnixNano" => nanos.(DateTime.add(start, 120)),
        "body" => %{"stringValue" => "claude_code.tool_result"},
        "attributes" =>
          ids ++
            [
              attr.("tool_name", "Skill"),
              attr.("tool_use_id", "#{id}-skill-#{name}"),
              attr.("success", true),
              attr.("tool_result_size_bytes", trunc(size * uniform.(0.9, 1.1))),
              attr.("tool_parameters", Jason.encode!(%{"skill_name" => name}))
            ]
      }
    end

  # Each turn ends with a Stop hook, and the person sends the next prompt.
  turns =
    for turn <- 1..max(1, trunc(hours * 2)), not autonomous do
      ended = DateTime.add(start, trunc(turn / (hours * 2 + 1) * hours * 3600))
      {ended, DateTime.add(ended, trunc(uniform.(20, 600))), Enum.random([8, 12, 40, 120, 400, 900])}
    end

  # As in real captures, a decision comes in a turn: after the first prompt.
  decisions =
    for i <- decided, {_ended, first, _length} <- Enum.take(turns, 1) do
      %{
        "timeUnixNano" => nanos.(DateTime.add(first, i * 30)),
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

  prompts =
    for {_ended, next, length} <- turns, agent == "claude_code" do
      %{
        "timeUnixNano" => nanos.(next),
        "body" => %{"stringValue" => "claude_code.user_prompt"},
        "attributes" => ids ++ [attr.("prompt_length", length)]
      }
    end

  logs.(team, requests ++ tools ++ decisions ++ skills ++ prompts)

  if agent == "claude_code" and not autonomous,
    do: metric.(team, "claude_code.active_time.total", finish, human * 3600, ids ++ [attr.("type", "user")])

  if agent == "claude_code" do
    metric.(team, "claude_code.active_time.total", finish, hours * 3600, ids ++ [attr.("type", "cli")])
  end

  start_rows =
    hook_rows.(
      %{"session_id" => id, "hook_event_name" => "SessionStart", "geared_config" => toolset_of.(config.(team, day, Enum.random(0..2)), agent)},
      # The repository where the session starts, as the client sends it.
      Map.put(headers, "x-geared-repo", "github.com/#{Enum.at(repos, :erlang.phash2(id, length(repos)))}"),
      start
    )

  turn_rows =
    Enum.flat_map(turns, fn {ended, next, length} ->
      hook_rows.(%{"session_id" => id, "hook_event_name" => "Stop"}, headers, ended) ++
        hook_rows.(%{"session_id" => id, "hook_event_name" => "UserPromptSubmit", "prompt_length" => length}, headers, next)
    end)

  size_rows =
    Enum.flat_map(calls, fn {i, tool, _fail, bytes, _command} ->
      hook_rows.(
        %{
          "session_id" => id,
          "hook_event_name" => "PostToolUse",
          "tool_use_id" => "#{id}-t#{i}",
          "tool_name" => tool,
          "tool_input_bytes" => trunc(uniform.(40, 400)),
          "tool_result_bytes" => bytes
        },
        headers,
        DateTime.add(start, i * 300)
      )
    end)

  {commit_rows, pr_rows} =
    if :rand.uniform() < 0.6 do
      repo = Enum.random(repos)
      commits = Enum.random(1..4)

      shas_rows =
        for c <- 1..commits do
          sha = hex.(40)
          at = DateTime.add(start, trunc(c / (commits + 1) * hours * 3600))

          if agent == "claude_code", do: metric.(team, "claude_code.commit.count", at, 1.0, ids)

          rows =
            hook_rows.(
              %{
                "session_id" => id,
                "tool_use_id" => "#{id}-c#{c}",
                "tool_input" => %{"command" => "git commit -m change"},
                "tool_response" => %{"stdout" => "[main #{String.slice(sha, 0, 7)}] change"}
              },
              Map.merge(headers, %{"x-geared-repo" => "git@github.com:#{repo}.git", "x-geared-head" => sha}),
              at
            )

          {sha, rows}
        end

      shas = Enum.map(shas_rows, &elem(&1, 0))

      # One roll, as in the demo: a pull request, a direct push of the last
      # commit to the default branch, or neither.
      delivery = :rand.uniform()

      if delivery >= 0.55 and delivery < 0.7 do
        Repo.insert!(%DirectDelivery{
          repo: repo,
          sha: List.last(shas),
          session_id: id,
          agent: agent,
          committed_at: finish,
          synced_at: DateTime.truncate(now, :second)
        })
      end

      pr_rows =
        if delivery < 0.55 do
          :counters.add(pr_number, 1, 1)
          number = 100 + :counters.get(pr_number, 1)
          url = "https://github.com/#{repo}/pull/#{number}"

          roll = :rand.uniform()

          state =
            cond do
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
              commit_shas: shas,
              commits_after_open: Enum.random([0, 0, 0, 1, 1, 2, 3]),
              merge_commit_sha: if(state == "merged", do: hex.(40)),
              synced_at: DateTime.truncate(now, :second)
            }
            |> struct!(signals.("agent", finish, team))
            |> Repo.insert!()
          end

          hook_rows.(
            %{
              "session_id" => id,
              "tool_use_id" => "#{id}-pr",
              "tool_input" => %{"command" => "gh pr create --fill"},
              "tool_response" => %{"stdout" => url}
            },
            headers,
            finish
          )
        else
          []
        end

      {Enum.flat_map(shas_rows, &elem(&1, 1)), pr_rows}
    else
      {[], []}
    end

  Activity.insert(Event, start_rows ++ turn_rows ++ size_rows ++ commit_rows ++ pr_rows)
end

started = System.monotonic_time(:second)


for {days_ago, title, team} <- [{60, "Default model is Sonnet 5.5", "platform"}, {30, "New CI runners", nil}, {10, "Review skill for all teams", nil}] do
  at = now |> DateTime.add(-days_ago * 86_400) |> DateTime.truncate(:second)
  Repo.insert!(%Geared.Annotations.Annotation{at: at, title: title, team: team})
end

sessions =
  people
  |> Task.async_stream(
    fn {i, person, team, repos} ->
      :rand.seed(:exsss, {7, 11, i})
      attendance = uniform.(0.7, 1.0)

      for day <- days..1//-1,
          date = DateTime.add(now, -day * 86_400),
          Date.day_of_week(DateTime.to_date(date)) <= 5,
          :rand.uniform() < attendance,
          _ <- 1..Enum.random(3..8),
          reduce: 0 do
        n ->
          session.(person, team, repos, date, day)
          n + 1
      end
    end,
    max_concurrency: 9,
    timeout: :infinity
  )
  |> Enum.sum_by(fn {:ok, n} -> n end)

IO.puts("Seeded #{sessions} sessions in #{System.monotonic_time(:second) - started} s.")

# Human pull requests in the same repositories, at the rate of the demo:
# the GitHub sync reads at most 30 for each repository in 30 days.
human_number = :counters.new(1, [])
:rand.seed(:exsss, {7, 11, 0})

for {team, repos} <- teams, repo <- repos, day <- days..1//-1 do
  date = DateTime.add(now, -day * 86_400)
  team_people = for {_, p, ^team, _} <- people, do: p

  for _ <- List.duplicate(nil, Enum.random([0, 0, 1, 1, 2])),
      Date.day_of_week(DateTime.to_date(date)) <= 5,
      team_people != [] do
    :counters.add(human_number, 1, 1)
    number = 500_000 + :counters.get(human_number, 1)
    opened = date |> DateTime.add(trunc(uniform.(8, 18) * 3600)) |> DateTime.truncate(:second)
    merged_at = DateTime.add(opened, trunc(uniform.(3, 120) * 3600))
    additions = trunc(uniform.(10, 300))
    roll = :rand.uniform()

    state =
      cond do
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
        author: Enum.random(team_people),
        author_kind: "human",
        opened_at: opened,
        merged_at: if(state == "merged", do: merged_at),
        closed_at: if(state != "open", do: merged_at),
        additions: additions,
        deletions: trunc(additions * uniform.(0.1, 0.6)),
        changed_files: Enum.random(1..7),
        commits_after_open: Enum.random([0, 0, 1, 1, 1, 2]),
        synced_at: DateTime.truncate(now, :second)
      }
      |> struct!(signals.("human", opened, team))
      |> Repo.insert!()
    end
  end
end

IO.puts("Seeded synthetic scale data in #{System.monotonic_time(:second) - started} s.")

# Real ingest writes rows in time order. The seed writes them for each
# person in parallel, so it puts the tables in time order, as real data is.
for table <- ["events", "metric_points"] do
  Repo.query!("CREATE INDEX scale_seed_time ON #{table} (time)", [], timeout: :infinity)
  Repo.query!("CLUSTER #{table} USING scale_seed_time", [], timeout: :infinity)
  Repo.query!("DROP INDEX scale_seed_time", [], timeout: :infinity)
end

Repo.query!("VACUUM ANALYZE", [], timeout: :infinity)
IO.puts("Sorted the tables by time in #{System.monotonic_time(:second) - started} s.")
