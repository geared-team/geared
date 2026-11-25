defmodule Geared.OutcomesTest do
  use Geared.DataCase, async: true

  alias Geared.{Activity, Analytics, Import, Ingest, Outcomes}
  alias Geared.Activity.Event
  alias Geared.Outcomes.PullRequest

  @session "22222222-2222-4222-8222-222222222222"
  @all %{since: ~U[1970-01-01 00:00:00Z], until: ~U[2100-01-01 00:00:00Z], team: nil, agent: nil}

  defp line(map), do: Jason.encode!(map) <> "\n"

  defp claude_transcript(dir) do
    base = %{"sessionId" => @session, "timestamp" => "2026-11-20T10:00:00.000Z"}

    use_block = fn id, cmd ->
      %{"type" => "tool_use", "id" => id, "name" => "Bash", "input" => %{"command" => cmd}}
    end

    result = fn id, text ->
      %{
        "type" => "tool_result",
        "tool_use_id" => id,
        "content" => [%{"type" => "text", "text" => text}]
      }
    end

    path = Path.join([dir, "claude", "p", "#{@session}.jsonl"])
    File.mkdir_p!(Path.dirname(path))

    File.write!(path, [
      line(
        Map.merge(base, %{
          "type" => "assistant",
          "message" => %{
            "content" => [
              use_block.("t1", "gh pr create --fill"),
              use_block.("t2", "gh pr view 9 --repo other/repo")
            ]
          }
        })
      ),
      line(
        Map.merge(base, %{
          "type" => "user",
          "message" => %{
            "content" => [
              result.("t1", "Creating pull request\nhttps://github.com/acme/shop/pull/7\n"),
              result.("t2", "https://github.com/other/repo/pull/9 by someone")
            ]
          }
        })
      )
    ])
  end

  defp codex_rollout(dir) do
    path = Path.join([dir, "codex", "2026", "rollout.jsonl"])
    File.mkdir_p!(Path.dirname(path))
    t = "2026-11-20T11:00:00.000Z"

    File.write!(path, [
      line(%{"type" => "session_meta", "timestamp" => t, "payload" => %{"id" => "codex-1"}}),
      line(%{
        "type" => "response_item",
        "timestamp" => t,
        "payload" => %{
          "type" => "function_call",
          "name" => "exec_command",
          "call_id" => "c1",
          "arguments" => Jason.encode!(%{"cmd" => "gh pr create --title Fix"})
        }
      }),
      line(%{
        "type" => "response_item",
        "timestamp" => t,
        "payload" => %{
          "type" => "function_call_output",
          "call_id" => "c1",
          "output" => "Exit code: 0\nhttps://github.com/acme/api/pull/3"
        }
      })
    ])
  end

  defp links do
    from(e in Event, where: e.kind == "pull_request", select: e.data["url"])
    |> Repo.all()
    |> Enum.sort()
  end

  @tag :tmp_dir
  test "the import links a session to a pull request only from gh pr create output", %{
    tmp_dir: dir
  } do
    claude_transcript(dir)
    codex_rollout(dir)

    # Both sessions already have OpenTelemetry data, which has no pull
    # request URL.
    records =
      for id <- [@session, "resumed"] do
        %{
          "timeUnixNano" => "1795600000000000000",
          "body" => %{"stringValue" => "claude_code.user_prompt"},
          "attributes" => [%{"key" => "session.id", "value" => %{"stringValue" => id}}]
        }
      end

    Ingest.ingest("logs", %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]})

    # A resumed session copies the same records into a new file with a new
    # session ID. The copy must not add a second link.
    copy = Path.join([dir, "claude", "p", "resumed.jsonl"])

    File.write!(
      copy,
      String.replace(
        File.read!(Path.join([dir, "claude", "p", "#{@session}.jsonl"])),
        @session,
        "resumed"
      )
    )

    # The original file is older than the copy.
    File.touch!(
      Path.join([dir, "claude", "p", "#{@session}.jsonl"]),
      System.os_time(:second) - 3600
    )

    opts = [claude_dir: "#{dir}/claude", codex_dir: "#{dir}/codex", days: 100_000]
    Import.run(opts)

    assert links() == [
             "https://github.com/acme/api/pull/3",
             "https://github.com/acme/shop/pull/7"
           ]

    assert Repo.one!(
             from e in Event,
               where: e.kind == "pull_request" and e.agent == "claude_code",
               select: e.session_id
           ) == @session

    # A file that an older parser read is read again.
    Repo.delete_all(from e in Event, where: e.kind == "pull_request")
    Repo.update_all("imported_files", set: [parser_version: 1])
    Import.run(opts)
    assert length(links()) == 2
  end

  test "sync reads a linked pull request and its code survival, and reads a merged one once" do
    link(@session, "https://github.com/acme/shop/pull/7", 7)
    test_pid = self()

    Req.Test.stub(Outcomes.GitHub, fn conn ->
      send(test_pid, {:github, conn.request_path})

      case conn.request_path do
        "/repos/acme/shop/pulls/7" ->
          Req.Test.json(conn, pr(7, merged_at: "2026-11-21T10:00:00Z"))

        "/repos/acme/shop/pulls/7/commits" ->
          Req.Test.json(conn, [%{"sha" => "a1", "commit" => %{"message" => "x"}}])

        "/repos/acme/shop/pulls/7/files" ->
          Req.Test.json(conn, [
            %{"filename" => "lib/a.ex", "additions" => 10, "status" => "modified"},
            %{"filename" => "old.ex", "additions" => 3, "status" => "removed"}
          ])

        # Blame of lib/a.ex: lines 1-6 come from the squash commit m1, line
        # 7 from a1, and lines 8-20 from other commits.
        "/graphql" ->
          ranges = [
            %{"startingLine" => 1, "endingLine" => 6, "commit" => %{"oid" => "m1"}},
            %{"startingLine" => 7, "endingLine" => 7, "commit" => %{"oid" => "a1"}},
            %{"startingLine" => 8, "endingLine" => 20, "commit" => %{"oid" => "zz"}}
          ]

          Req.Test.json(conn, %{
            "data" => %{"repository" => %{"object" => %{"blame" => %{"ranges" => ranges}}}}
          })
      end
    end)

    assert %{fetched: 1, errors: []} = Outcomes.sync()
    assert %{state: "merged", commit_shas: ["a1"], surviving_lines: 7} = Repo.one!(PullRequest)
    assert_received {:github, "/graphql"}
    assert_received {:github, "/repos/acme/shop/pulls/7"}

    assert %{fetched: 0} = Outcomes.sync()
    refute_received {:github, "/repos/acme/shop/pulls/7"}
    refute_received {:github, "/graphql"}
  end

  test "sync links an agent commit to the pull requests that contain it" do
    for {sha, repo} <- [{"c1", "acme/shop"}, {"unpushed", "acme/shop"}] do
      Activity.insert(Event, [
        %{
          source: "hook",
          source_key: "commit:#{sha}",
          agent: "claude_code",
          name: "test",
          kind: "commit",
          session_id: "s1",
          time: DateTime.utc_now(),
          data: %{"sha" => sha, "repo" => repo},
          attributes: %{"team.name" => "platform"}
        }
      ])
    end

    url = "https://github.com/acme/shop/pull/8"

    Req.Test.stub(Outcomes.GitHub, fn conn ->
      case conn.request_path do
        "/repos/acme/shop/commits/c1/pulls" ->
          Req.Test.json(conn, [%{"html_url" => url, "number" => 8}])

        "/repos/acme/shop/commits/unpushed/pulls" ->
          conn |> Plug.Conn.put_status(422) |> Req.Test.json(%{"message" => "No commit found"})

        "/repos/acme/shop/pulls/8" ->
          Req.Test.json(conn, pr(8, []))

        "/repos/acme/shop/pulls/8/commits" ->
          Req.Test.json(conn, [%{"sha" => "c1"}])
      end
    end)

    assert %{commit_links: 1, fetched: 1, errors: []} = Outcomes.sync()

    assert [%{session_id: "s1", attributes: %{"team.name" => "platform"}, data: %{"sha" => "c1"}}] =
             Repo.all(from e in Event, where: e.kind == "pull_request")

    # A linked commit is not asked for again.
    assert %{commit_links: 0} = Outcomes.sync()
  end

  test "a GraphQL error leaves the survival of a pull request unchecked" do
    insert_pr(1, "merged")
    Repo.update_all(PullRequest, set: [merge_commit_sha: "m1"])

    Req.Test.stub(Outcomes.GitHub, fn conn ->
      case conn.request_path do
        "/repos/acme/shop/pulls/1/files" ->
          Req.Test.json(conn, [%{"filename" => "a.ex", "additions" => 10, "status" => "added"}])

        "/graphql" ->
          Req.Test.json(conn, %{"data" => nil, "errors" => [%{"type" => "RATE_LIMITED"}]})
      end
    end)

    assert [{_url, {:graphql, _}}] = Outcomes.measure_survival()
    assert %{surviving_lines: nil, survival_checked_at: nil} = Repo.one!(PullRequest)
  end

  test "outcomes: merge rate leaves open pull requests out, and split cost never exceeds session cost" do
    # Session A costs $3 and opened two pull requests. Session B costs $1.
    request(@session, 3.0)
    request("b", 1.0)
    link(@session, "https://github.com/acme/shop/pull/1", 1)
    link(@session, "https://github.com/acme/shop/pull/2", 2)
    link("b", "https://github.com/acme/shop/pull/2", 2)
    link("b", "https://github.com/acme/shop/pull/3", 3)

    insert_pr(1, "merged")
    insert_pr(2, "closed")
    insert_pr(3, "open")

    o = Analytics.outcomes(@all)
    cost = Map.new(o.rows, &{&1.number, &1.cost})

    assert o.opened == 3
    assert o.merge_rate == 0.5
    assert cost == %{1 => 1.5, 2 => 2.0, 3 => 0.5}
    assert Enum.sum(Map.values(cost)) == 4.0
    assert o.cost_per_merged == 1.5
  end

  defp link(session, url, number) do
    Activity.insert(Event, [
      %{
        source: "import",
        source_key: "pr:#{url}:#{session}",
        agent: "claude_code",
        name: "test",
        kind: "pull_request",
        session_id: session,
        time: ~U[2026-11-20 10:00:00.000000Z],
        data: %{"url" => url, "repo" => "acme/shop", "number" => number},
        attributes: %{}
      }
    ])
  end

  defp request(session, cost) do
    Activity.insert(Event, [
      %{
        source: "import",
        source_key: "req:#{session}",
        agent: "claude_code",
        name: "test",
        kind: "request",
        session_id: session,
        time: ~U[2026-11-20 10:00:00.000000Z],
        data: %{"cost_usd" => cost},
        attributes: %{}
      }
    ])
  end

  defp insert_pr(number, state) do
    Repo.insert!(%PullRequest{
      url: "https://github.com/acme/shop/pull/#{number}",
      repo: "acme/shop",
      number: number,
      state: state,
      opened_at: ~U[2026-11-20 10:00:00Z],
      merged_at: if(state == "merged", do: ~U[2026-11-20 12:00:00Z]),
      additions: 10,
      deletions: 1,
      synced_at: ~U[2026-11-21 00:00:00Z]
    })
  end

  defp pr(number, opts) do
    %{
      "number" => number,
      "title" => "A change",
      "state" => "closed",
      "draft" => false,
      "user" => %{"login" => "dev"},
      "created_at" => "2026-11-20T10:00:00Z",
      "merged_at" => opts[:merged_at],
      "closed_at" => opts[:merged_at],
      "additions" => 10,
      "deletions" => 2,
      "changed_files" => 1,
      "merge_commit_sha" => "m1"
    }
  end
end
