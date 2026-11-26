defmodule Geared.OutcomesTest do
  use Geared.DataCase, async: true

  alias Geared.{Activity, Analytics, Outcomes}
  alias Geared.Activity.Event
  alias Geared.Outcomes.PullRequest

  @session "22222222-2222-4222-8222-222222222222"
  @merge "eaaff4cd30a839e7445bd8d4b9b913d31e2533af"
  @fixtures "test/support/fixtures/github"

  defp fixture(name), do: "#{@fixtures}/#{name}" |> File.read!() |> Jason.decode!()

  @all %{
    since: ~U[1970-01-01 00:00:00Z],
    until: ~U[2100-01-01 00:00:00Z],
    teams: :all,
    agent: nil
  }

  test "sync reads a linked pull request and its code survival, and reads a merged one once" do
    link(@session, "https://github.com/acme/shop/pull/7", 7)
    test_pid = self()

    Req.Test.stub(Outcomes.GitHub, fn conn ->
      send(test_pid, {:github, conn.request_path})

      case conn.request_path do
        "/repos/acme/shop/pulls/7" ->
          merged = DateTime.utc_now() |> DateTime.add(-86_400) |> DateTime.to_iso8601()
          Req.Test.json(conn, pr(7, merged_at: merged))

        # Recorded from GitHub: one approval.
        "/repos/acme/shop/pulls/7/reviews" ->
          Req.Test.json(conn, fixture("nx_pr_1904_reviews.json"))

        # Recorded from GitHub: all checks on the merge commit passed.
        "/repos/acme/shop/commits/" <> _ ->
          Req.Test.json(conn, fixture("nx_merge_check_runs.json"))

        # The default branch has a revert of the merge commit, in the words
        # of a real revert commit.
        "/repos/acme/shop/commits" ->
          revert = fixture("lv_revert_commit.json")
          Req.Test.json(conn, [revert])

        # One commit before the pull request was opened, one after.
        "/repos/acme/shop/pulls/7/commits" ->
          Req.Test.json(conn, [
            %{"sha" => "a1", "commit" => %{"committer" => %{"date" => "2026-11-20T09:00:00Z"}}},
            %{"sha" => "a2", "commit" => %{"committer" => %{"date" => "2026-11-20T15:00:00Z"}}}
          ])

        "/repos/acme/shop/pulls/7/files" ->
          Req.Test.json(conn, [
            %{"filename" => "lib/a.ex", "additions" => 10, "status" => "modified"},
            %{"filename" => "old.ex", "additions" => 3, "status" => "removed"}
          ])

        # Blame of lib/a.ex: lines 1-6 come from the squash commit m1, line
        # 7 from a1, and lines 8-20 from other commits.
        "/graphql" ->
          ranges = [
            %{"startingLine" => 1, "endingLine" => 6, "commit" => %{"oid" => @merge}},
            %{"startingLine" => 7, "endingLine" => 7, "commit" => %{"oid" => "a1"}},
            %{"startingLine" => 8, "endingLine" => 20, "commit" => %{"oid" => "zz"}}
          ]

          Req.Test.json(conn, %{
            "data" => %{"repository" => %{"object" => %{"blame" => %{"ranges" => ranges}}}}
          })
      end
    end)

    assert %{fetched: 1, errors: []} = Outcomes.sync()

    assert %{
             state: "merged",
             commit_shas: ["a1", "a2"],
             commits_after_open: 1,
             surviving_lines: 7,
             reviews: 1,
             reviewers: ["josevalim"],
             merge_checks: "success",
             revert_sha: "6e5f11198f" <> _
           } = pr = Repo.one!(PullRequest)

    assert pr.reverted_at

    assert [{0, 7}] =
             Repo.all(from s in "pull_request_survival", select: {s.age_days, s.surviving_lines})

    assert_received {:github, "/graphql"}
    assert_received {:github, "/repos/acme/shop/pulls/7"}
    assert_received {:github, "/repos/acme/shop/commits"}

    # A merged pull request is not read again, its survival at this age is
    # known, its checks passed and it is already reverted.
    assert %{fetched: 0, errors: []} = Outcomes.sync()
    refute_received {:github, "/repos/acme/shop/pulls/7"}
    refute_received {:github, "/graphql"}
    refute_received {:github, "/repos/acme/shop/commits"}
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

        "/repos/acme/shop/pulls/8/reviews" ->
          Req.Test.json(conn, [])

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
      "merge_commit_sha" => @merge
    }
  end
end
