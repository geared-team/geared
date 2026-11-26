# Synthetic demo data: 4 teams, 22 people and 28 days of Claude Code and
# Codex sessions, sent through the same ingest paths as real data
# (OpenTelemetry and agent hooks), plus GitHub pull request rows, direct
# pushes and production deployments for acme/api and acme/web.
#
# Every number here is made up. Use a separate database:
#
#     GEARED_DEV_DB=geared_demo mix ecto.create
#     GEARED_DEV_DB=geared_demo mix ecto.migrate
#     GEARED_DEV_DB=geared_demo mix run priv/repo/demo_seeds.exs

alias Geared.{Ingest, Repo}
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

for {team, {people, repos}} <- teams, person <- people, day <- 28..1//-1 do
  date = DateTime.add(now, -day * 86_400)
  weekday = Date.day_of_week(DateTime.to_date(date))

  if weekday <= 5 and :rand.uniform() < usage[person] do
    for _ <- 1..Enum.random([1, 1, 2, 3]) do
      id = uuid.()
      agent = if :rand.uniform() < 0.8, do: "claude_code", else: "codex"
      email = "#{person}@acme.dev"
      start = date |> DateTime.add(-(trunc(uniform.(0, 9)) * 3600)) |> DateTime.truncate(:second)
      hours = uniform.(0.3, 6.0)
      finish = DateTime.add(start, trunc(hours * 3600))
      human = hours * uniform.(0.08, 0.35)
      session_key = if agent == "codex", do: "conversation.id", else: "session.id"
      ids = [attr.(session_key, id), attr.("user.email", email)]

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
            %{
              "timeUnixNano" => nanos.(at),
              "body" => %{"stringValue" => "codex.sse_event"},
              "attributes" =>
                ids ++
                  [
                    attr.("event.kind", "response.completed"),
                    attr.("model", "gpt-5.6-terra"),
                    attr.("input_token_count", trunc(uniform.(20_000, 120_000))),
                    attr.("cached_token_count", trunc(uniform.(15_000, 100_000))),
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

      # People approve `mix test` by hand in some Claude Code sessions.
      prompts =
        for i <- 1..3, agent == "claude_code", :rand.uniform() < 0.3 do
          %{
            "timeUnixNano" => nanos.(DateTime.add(start, i * 300)),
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

      # Some Claude Code sessions load a skill.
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
                  attr.("tool_parameters", Jason.encode!(%{"skill" => name}))
                ]
          }
        end

      logs.(team, requests ++ tools ++ prompts ++ skills)

      # Codex reports no human time, so its turns come from the hook.
      if agent == "codex" do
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

      if agent == "claude_code" do
        metric.(team, "claude_code.active_time.total", finish, human * 3600, ids ++ [attr.("type", "user")])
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

        # One roll: a pull request, a direct push of the last commit to the
        # default branch, or neither. A commit is never in both.
        delivery = :rand.uniform()

        if delivery >= 0.55 and delivery < 0.7 do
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

        if delivery < 0.55 do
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
            Repo.insert!(%PullRequest{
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
            })
          end
        end
      end
    end
  end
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
        where: p.repo == ^repo and p.state == "merged",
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
