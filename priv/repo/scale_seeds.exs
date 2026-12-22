# Synthetic data at company scale, to measure the pages: by default 200
# people in 15 teams, 180 days, 3 to 8 sessions for each person on each
# working day and one on-call session per weekend day. The sessions have the shape of the demo sessions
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

Code.require_file("seed_session.exs", __DIR__)
Code.require_file("seed_pull_request.exs", __DIR__)
alias Geared.{SeedSession, SeedPullRequest}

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

attr = &SeedSession.attr/2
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

now = DateTime.new!(Date.utc_today(), ~T[00:00:00])
reviewers = Enum.map(people, &elem(&1, 1)) |> Enum.take(4)

# A few configurations for each team, changed every 30 days. The MCP
# servers, plugins and rule counts come from the same seed, so they add no
# random draw and the rest of the data stays the same.
config = fn team, day, variant ->
  seed = :erlang.phash2({team, div(day, 30), variant})
  h = fn part -> :crypto.hash(:sha256, "#{seed}#{part}") |> Base.encode16(case: :lower) |> binary_part(0, 16) end
  servers = ["claude-in-chrome"] ++ Enum.take(["github", "linear", "sentry"], 1 + rem(seed, 3))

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

session = fn person, team, repos, date, day, number ->
  id = uuid.()
  agent = if :rand.uniform() < 0.8, do: "claude_code", else: "codex"
  autonomous = :rand.uniform() < 0.15

  repo = Enum.random(repos)
  start = DateTime.add(date, Enum.random(8..16) * 3600)
  finish = DateTime.add(start, Enum.random(1080..21_600))
  switched = team == "platform" and day <= 60
  session = SeedSession.build(id, agent, "#{person}@acme.dev", start, finish, autonomous, switched)
  ids = session.ids
  headers = %{"x-geared-agent" => agent, "x-geared-team" => team}

  skills =
    for name <- ~w(elixir phoenix ecto humanizer), agent == "claude_code", :rand.uniform() < 0.15 do
      SeedSession.skill(ids, id, name, SeedSession.at(session.first, 10))
    end

  turns = for t <- session.turns, do: {t, Enum.random([8, 12, 40, 120, 400, 900])}
  prompts =
    for {t, length} <- turns, agent == "claude_code" do
      SeedSession.log(t.start, "claude_code.user_prompt", ids ++ [attr.("prompt.id", t.prompt), attr.("prompt_length", length)])
    end

  keyboard_seconds = SeedSession.keyboard_seconds(session.turns, Enum.map(turns, &elem(&1, 1)))
  calls = session.calls ++ skills
  logs.(team, session.requests ++ Enum.map(calls, & &1.result) ++ session.decisions ++ prompts)

  if agent == "claude_code" and not autonomous,
    do: metric.(team, "claude_code.active_time.total", finish, keyboard_seconds, ids ++ [attr.("type", "user")])

  if agent == "claude_code" do
    metric.(team, "claude_code.active_time.total", finish, DateTime.diff(finish, start) / 1, ids ++ [attr.("type", "cli")])
  end

  start_rows =
    hook_rows.(
      %{"session_id" => id, "hook_event_name" => "SessionStart", "geared_config" => toolset_of.(config.(team, day, Enum.random(0..2)), agent)},
      # The repository where the session starts, as the client sends it.
      Map.put(headers, "x-geared-repo", "github.com/#{repo}"),
      start
    )

  turn_rows =
    Enum.flat_map(turns, fn {t, length} ->
      hook_rows.(%{"session_id" => id, "hook_event_name" => "UserPromptSubmit", "prompt_id" => t.prompt, "prompt_length" => length}, headers, t.start) ++
        hook_rows.(%{"session_id" => id, "hook_event_name" => "Stop", "prompt_id" => t.prompt}, headers, t.stop)
    end)

  size_rows =
    Enum.flat_map(calls, fn call ->
      hook_rows.(
        %{"session_id" => id, "hook_event_name" => "PostToolUse", "tool_use_id" => call.id,
          "tool_name" => call.tool, "tool_input_bytes" => Enum.random(40..400), "tool_result_bytes" => call.bytes},
        headers, call.at)
    end)

  {commit_rows, pr_rows} =
    if :rand.uniform() < 0.6 do
      commits = Enum.random(1..4)

      shas_rows =
        for c <- 1..commits do
          sha = hex.(40)
          at = SeedSession.at(session.last, 80 + 3 * c)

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
          committed_at: SeedSession.at(session.last, 80 + 3 * commits),
          synced_at: DateTime.truncate(now, :second)
        })
      end

      pr_rows =
        if delivery < 0.55 do
          url = "https://github.com/#{repo}/pull/#{number}"

          SeedPullRequest.build(%{team: team, reviewers: reviewers, repo: repo, number: number, author: person, opened_at: finish, commit_shas: shas}, now) |> Repo.insert!()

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
          rem(day, people_count) == i - 1 or (Date.day_of_week(DateTime.to_date(date)) <= 5 and :rand.uniform() < attendance),
          slot <- 1..if(Date.day_of_week(DateTime.to_date(date)) <= 5, do: Enum.random(3..8), else: 1),
          reduce: 0 do
        n ->
          number = 100 + ((i - 1) * days + day - 1) * 8 + slot
          session.(person, team, repos, date, day, number)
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
    number = 100 + people_count * days * 8 + :counters.get(human_number, 1)
    opened = date |> DateTime.add(trunc(uniform.(8, 18) * 3600)) |> DateTime.truncate(:second)
    SeedPullRequest.build(%{team: team, reviewers: reviewers, repo: repo, number: number, author: Enum.random(team_people), opened_at: opened}, now) |> Repo.insert!()
  end
end

import Ecto.Query, only: [from: 2]
Repo.all(from p in PullRequest, where: p.author_kind == "agent", select: p.url)
|> Enum.chunk_every(1000)
|> Enum.each(&Geared.Outcomes.refresh_first_links/1)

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
