defmodule Geared.OutcomesTest do
  @moduledoc """
  The responses come from the public GitHub API (test/support/fixtures/github).
  Sessions, costs and links come in through the real ingest paths. No test
  here calls GitHub: see `Geared.Outcomes.ExternalTest` for that.
  """

  use Geared.DataCase, async: true, group: :pull_requests

  alias Geared.{Analytics, Ingest, Outcomes}
  alias Geared.Activity
  alias Geared.Activity.Event
  alias Geared.Outcomes.{PullRequest, Signals}

  @fixtures "test/support/fixtures/github"
  @nx "https://github.com/elixir-nx/nx/pull"

  @all %{
    since: ~U[1970-01-01 00:00:00Z],
    until: ~U[2100-01-01 00:00:00Z],
    teams: :all,
    agent: nil
  }

  defp fixture(name), do: "#{@fixtures}/#{name}" |> File.read!() |> Jason.decode!()

  defp listed(number), do: Enum.find(fixture("nx_pulls.json"), &(&1["number"] == number))

  # The responses that `Outcomes.fetch/1` reads for nx#1904.
  defp nx_1904 do
    %{
      pr: fixture("nx_pr_1904.json"),
      commits: fixture("nx_pr_1904_commits.json"),
      reviews: fixture("nx_pr_1904_reviews.json"),
      files: fixture("nx_pr_1904_files.json"),
      check_runs: fixture("nx_head_check_runs.json")["check_runs"]
    }
  end

  # Stores a pull request from the list response, as the sync stores it.
  defp store(number, kind) do
    responses = %{pr: listed(number), commits: [], reviews: [], files: [], check_runs: []}

    Outcomes.upsert([
      Outcomes.pull_request_attrs("#{@nx}/#{number}", "elixir-nx/nx", kind, responses)
    ])
  end

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # A Claude Code session with one priced model request, through OTLP.
  defp session(id, cost, stamp \\ %{}) do
    at = "#{DateTime.to_unix(~U[2026-11-20 10:00:00Z], :nanosecond)}"

    Ingest.ingest(
      "logs",
      %{
        "resourceLogs" => [
          %{
            "scopeLogs" => [
              %{
                "logRecords" => [
                  %{
                    "timeUnixNano" => at,
                    "body" => %{"stringValue" => "claude_code.api_request"},
                    "attributes" => [
                      attr("session.id", id),
                      attr("request_id", "r-#{id}"),
                      attr("cost_usd", "#{cost}")
                    ]
                  }
                ]
              }
            ]
          }
        ]
      },
      stamp
    )
  end

  # The agent hook reports `gh pr create` in a session.
  defp link(session, url, stamp \\ %{}) do
    Ingest.hook(
      %{
        "session_id" => session,
        "hook_event_name" => "PostToolUse",
        "tool_name" => "Bash",
        "tool_use_id" => "t-#{session}-#{url}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url <> "\n"}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "1795600000"},
      stamp
    )
  end

  describe "pull request rows from GitHub responses" do
    test "a recorded pull request gets its reviews, test files, CI result and rubber stamp" do
      attrs = Outcomes.pull_request_attrs("#{@nx}/1904", "elixir-nx/nx", "human", nx_1904())

      assert %{
               state: "merged",
               author_kind: "human",
               commit_shas: ["68a7bb416c8073a52f92682cddf9cc32cd27a610"],
               commits_after_open: 0,
               reviews: 1,
               reviewers: ["josevalim"],
               changes_requested: 0,
               # exla/test/exla/memory_tracking_test.exs
               test_files: true,
               # Two EXLA jobs failed on the head commit a day before the merge.
               ci_failed: true,
               # One approval with no text and no inline comments.
               rubber_stamp: true,
               issue_keys: []
             } = attrs

      Outcomes.upsert([attrs])
      assert %PullRequest{author_kind: "human", ci_failed: true} = Repo.one!(PullRequest)
    end

    test "a pull request without reviews or readable check runs has no rubber stamp and no CI result" do
      pr = fixture("lv_pr_3335.json")
      # check_runs is nil when the token cannot read check runs.
      responses = %{pr: pr, commits: [], reviews: [], files: [], check_runs: nil}

      attrs =
        Outcomes.pull_request_attrs(
          pr["html_url"],
          "phoenixframework/phoenix_live_view",
          "agent",
          responses
        )

      assert %{rubber_stamp: nil, ci_failed: nil, test_files: false, reviews: 0} = attrs
    end
  end

  describe "signals" do
    test "test files are found by directory or by name" do
      assert Signals.test_file?("exla/test/exla/memory_tracking_test.exs")
      assert Signals.test_file?("tests/test_api.py")
      assert Signals.test_file?("spec/models/user_spec.rb")
      assert Signals.test_file?("src/__tests__/a.js")
      assert Signals.test_file?("src/button.test.tsx")
      assert Signals.test_file?("pkg/handler_test.go")
      refute Signals.test_file?("exla/lib/exla/client.ex")
      refute Signals.test_file?("lib/inspec/latest.ex")
      refute Signals.test_file?("docs/testing.md")
    end

    test "a CI failure counts only before the merge, and a pull request without runs is unknown" do
      runs = fixture("nx_head_check_runs.json")["check_runs"]

      assert Signals.ci_failed?(runs, ~U[2026-11-20 13:13:47Z])
      assert Signals.ci_failed?(runs, nil)
      refute Signals.ci_failed?(runs, ~U[2026-11-19 10:45:00Z])
      refute Signals.ci_failed?(fixture("nx_merge_check_runs.json")["check_runs"], nil)
      assert Signals.ci_failed?([], nil) == nil
    end

    test "an approval is a rubber stamp without review comments, or within 5 minutes of the last commit" do
      %{pr: pr, reviews: [approval], commits: [commit]} = nx_1904()
      assert Signals.rubber_stamp?(pr, [approval], [commit])

      # The same approval on a pull request with an inline comment, a day
      # after the commit.
      discussed = %{pr | "review_comments" => 1}
      refute Signals.rubber_stamp?(discussed, [approval], [commit])

      # The same approval 4 minutes after the commit.
      quick = put_in(commit, ["commit", "committer", "date"], "2026-11-19T15:12:41Z")
      assert Signals.rubber_stamp?(discussed, [approval], [quick])

      # A commit after the approval does not count.
      late = put_in(commit, ["commit", "committer", "date"], "2026-11-19T15:17:00Z")
      refute Signals.rubber_stamp?(discussed, [approval], [commit, late])

      assert Signals.rubber_stamp?(pr, [], [commit]) == nil
    end

    test "issue keys come from Jira keys in titles and branches, and GitHub references in bodies" do
      keys = fn pr, repo ->
        Signals.issue_keys(repo, pr["title"], pr["body"], pr["head"]["ref"])
      end

      kafka = Map.new(fixture("kafka_pulls.json"), &{&1["number"], keys.(&1, "apache/kafka")})

      # "KAFKA-21658: ..." with branch "lucliu/KAFKA-21658", and a reference
      # to another pull request in the body.
      assert kafka[24398] == ["KAFKA-21658", "apache/kafka#24379"]
      assert kafka[24390] == ["KAFKA-21659"]
      # "MINOR: ..." with branch "sticky_rack".
      assert kafka[24397] == []

      # A bare #1865 gets the repository, owner/repo#1865 stays.
      assert keys.(listed(1880), "elixir-nx/nx") == ["elixir-nx/nx#1865", "elixir-nx/nx#1881"]
      # Branches such as "zero-size-3" and "pv-feat/upgrade-to-xla-0.11" have no key.
      assert keys.(listed(1887), "elixir-nx/nx") == ["elixir-nx/nx#1647", "elixir-nx/nx#1886"]
      assert keys.(listed(1878), "elixir-nx/nx") == []

      # Linear branches use small letters. Standards and HTML entities are not keys.
      assert Signals.issue_keys(
               "a/b",
               "Use UTF-8 and SHA-256",
               "&#123; fixes #9",
               "george/eng-42-fix"
             ) ==
               ["ENG-42", "a/b#9"]

      assert Signals.issue_keys("a/b", "Bump", nil, "dependabot/npm_and_yarn/lodash-4.17.21") ==
               []
    end
  end

  describe "the human baseline" do
    test "picks human pull requests of the window, without bots, linked or merged ones, under a cap" do
      listed = fixture("nx_pulls.json") ++ [fixture("phoenix_pr_6893.json")]
      linked = MapSet.new(["#{@nx}/1904"])

      stored = fn number, state, tests ->
        {"#{@nx}/#{number}",
         %{
           state: state,
           test_files: tests,
           repo: "elixir-nx/nx",
           number: number,
           author_kind: "human"
         }}
      end

      known =
        Map.new([
          # Merged and read with the signals: done.
          stored.(1905, "merged", true),
          # Merged, but read before Geared kept the signals.
          stored.(1906, "merged", nil),
          stored.(1908, "open", false),
          # Opened before the window, open at the last read, or closed.
          stored.(1898, "open", false),
          stored.(1893, "closed", false)
        ])

      since = ~U[2026-11-10 00:00:00Z]

      {targets, cut?} =
        Outcomes.baseline_targets("elixir-nx/nx", listed, linked, known, since, 30)

      # 8 pull requests opened since November 10, without nx#1904 (linked)
      # and nx#1905 (done), and with nx#1898 (open at the last read). The
      # Dependabot pull request is a bot. Pull requests that Geared never
      # read come first.
      assert Enum.map(targets, & &1["number"]) == [1909, 1903, 1902, 1901, 1908, 1906, 1898]
      refute cut?
      assert Enum.all?(targets, &(&1["kind"] == "human"))

      assert {[%{"number" => 1909}, _, _], true} =
               Outcomes.baseline_targets("elixir-nx/nx", listed, linked, known, since, 3)
    end

    test "a merged pull request is read again only when it has no signals yet" do
      assert Outcomes.done?(%{state: "merged", test_files: false})
      refute Outcomes.done?(%{state: "merged", test_files: nil})
      refute Outcomes.done?(%{state: "closed", test_files: true})
      refute Outcomes.done?(nil)
    end

    test "a stored human pull request becomes an agent one when a session links it later" do
      store(1903, "human")
      link("s1", "#{@nx}/1903")
      Outcomes.mark_authors()

      assert %PullRequest{author_kind: "agent"} = Repo.one!(PullRequest)
    end
  end

  test "an agent commit gets a link to the pull request that GitHub gives for it" do
    sha = "68a7bb416c8073a52f92682cddf9cc32cd27a610"

    Ingest.hook(
      %{
        "session_id" => "s1",
        "hook_event_name" => "PostToolUse",
        "tool_name" => "Bash",
        "tool_use_id" => "t1",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[exla-allocator-limit 68a7bb4] x\n"}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "git@github.com:elixir-nx/nx.git",
        "x-geared-head" => sha
      },
      %{"team.name" => "platform"}
    )

    since = DateTime.add(DateTime.utc_now(), -86_400)
    assert [commit] = Outcomes.pending_commits(since)
    assert %{sha: ^sha, repo: "elixir-nx/nx"} = commit

    links = Enum.map(fixture("nx_commit_pulls.json"), &Outcomes.commit_link(commit, &1))
    Activity.insert(Event, links)

    assert [%{session_id: "s1", attributes: %{"team.name" => "platform"}, data: data}] =
             Repo.all(from e in Event, where: e.kind == "pull_request")

    assert data == %{
             "url" => "#{@nx}/1904",
             "repo" => "elixir-nx/nx",
             "number" => 1904,
             "sha" => sha
           }

    # A linked commit is not asked for again.
    assert Outcomes.pending_commits(since) == []
  end

  # An agent commit in elixir-nx/nx that the hook reports at `time`.
  defp commit(session, sha, time) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{sha}",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main #{String.slice(sha, 0, 7)}] x\n"}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(time)}",
        "x-geared-repo" => "git@github.com:elixir-nx/nx.git",
        "x-geared-head" => sha
      }
    )
  end

  describe "direct pushes" do
    test "an old commit without a pull request is marked, and a young one is asked again" do
      now = DateTime.utc_now(:second)
      old = String.duplicate("a", 40)
      young = String.duplicate("b", 40)
      linked = String.duplicate("c", 40)
      commit("s1", old, DateTime.add(now, -8 * 86_400))
      commit("s2", young, DateTime.add(now, -6 * 86_400))
      commit("s3", linked, DateTime.add(now, -8 * 86_400))

      since = DateTime.add(now, -30 * 86_400)
      pending = Map.new(Outcomes.pending_commits(since), &{&1.sha, &1})

      # GitHub answers [] for a commit that no pull request contains.
      answers = [
        {pending[old], []},
        {pending[young], []},
        {pending[linked], fixture("nx_commit_pulls.json")}
      ]

      assert Outcomes.add_direct(answers, now) == 1
      assert [%{sha: ^old, session_id: "s1"}] = Repo.all(Geared.Outcomes.DirectDelivery)

      assert since |> Outcomes.pending_commits() |> Enum.map(& &1.sha) |> Enum.sort() ==
               [young, linked]

      # The next sync gives the same answers: nothing new is stored.
      assert Outcomes.add_direct(answers, now) == 0
    end
  end

  test "a pull request keeps its earliest link, in whatever order the link and the sync arrive" do
    first = fn number ->
      pr = Repo.get_by!(PullRequest, url: "#{@nx}/#{number}")
      {pr.first_session_id, pr.first_agent, pr.first_linked_at}
    end

    # The sync stores the pull request before the link, and after it.
    store(1903, "agent")
    link("s1", "#{@nx}/1903")
    link("s2", "#{@nx}/1904")
    store(1904, "agent")

    assert first.(1903) == {"s1", "claude_code", ~U[2026-11-25 09:46:40.000000Z]}
    assert first.(1904) == {"s2", "claude_code", ~U[2026-11-25 09:46:40.000000Z]}

    # The sync finds the pull request of an older agent commit of s3. Its
    # link comes later, but has the earlier time of the commit.
    Ingest.hook(
      %{
        "session_id" => "s3",
        "tool_use_id" => "t-s3",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main 68a7bb4] x\n"}
      },
      %{
        "x-geared-agent" => "codex",
        "x-geared-time" => "1795500000",
        "x-geared-repo" => "git@github.com:elixir-nx/nx.git",
        "x-geared-head" => "68a7bb416c8073a52f92682cddf9cc32cd27a610"
      }
    )

    [commit] = Outcomes.pending_commits(~U[2026-01-01 00:00:00Z])

    Activity.insert(
      Event,
      Enum.map(fixture("nx_commit_pulls.json"), &Outcomes.commit_link(commit, &1))
    )

    assert first.(1904) == {"s3", "codex", ~U[2026-11-24 06:00:00.000000Z]}

    # A later link and a new sync keep the earliest link.
    link("s4", "#{@nx}/1904")
    store(1904, "agent")
    assert first.(1904) == {"s3", "codex", ~U[2026-11-24 06:00:00.000000Z]}
  end

  describe "outcomes" do
    setup do
      # Session a costs $3 and links nx#1904 (merged) and nx#1906 (merged,
      # refers to #1807 and #1889). Session b costs $1 and links nx#1906
      # and nx#1902 (closed).
      session("a", 3.0)
      session("b", 1.0)
      link("a", "#{@nx}/1904")
      link("a", "#{@nx}/1906")
      link("b", "#{@nx}/1906")
      link("b", "#{@nx}/1902")

      for n <- [1904, 1906, 1902], do: store(n, "agent")
      # Human pull requests in the same repository: two merged, one open.
      for n <- [1903, 1905, 1901], do: store(n, "human")
      :ok
    end

    test "merge rate leaves open pull requests out, and split cost never exceeds session cost" do
      o = Analytics.outcomes(@all)
      cost = Map.new(o.rows, &{&1.number, &1.cost})

      assert length(o.rows) == 3
      assert_in_delta o.agent.merge_rate, 2 / 3, 0.001
      assert cost == %{1904 => 1.5, 1906 => 2.0, 1902 => 0.5}
    end

    test "agent and human pull requests get the same numbers" do
      o = Analytics.outcomes(@all)

      assert %{prs: 3, merged: 2} = o.agent
      assert %{prs: 3, merged: 2, merge_rate: 1.0} = o.human
      assert o.human.median_hours_to_merge > 0
    end

    test "the Wear baseline counts pull requests merged in the window, as Wear does" do
      assert %{agent: %{merged: 2}, human: %{merged: 2}} = Analytics.baseline(@all)

      # nx#1906 merged on November 22. nx#1904, nx#1903 and nx#1905 merged
      # on November 20.
      late = %{@all | since: ~U[2026-11-21 00:00:00Z]}
      assert %{agent: %{merged: 1}, human: %{merged: 0}} = Analytics.baseline(late)
    end

    test "spend by issue splits each session across the keys of its pull requests" do
      issues = Geared.Analytics.Outcomes.spend_by_issue(@all)
      by_key = Map.new(issues, &{&1.key, &1})

      # Session a: nx#1904 (no key) and nx#1906 (two keys), so $1 for each
      # key. Session b: nx#1906 and nx#1902 (no key), so $0.33 for each.
      assert_in_delta by_key["elixir-nx/nx#1807"].cost, 4 / 3, 0.001
      assert_in_delta by_key[nil].cost, 4 / 3, 0.001
      assert %{prs: 1, merged: 1} = by_key["elixir-nx/nx#1889"]
      assert %{prs: 2, merged: 1} = by_key[nil]
      assert_in_delta Enum.sum_by(issues, & &1.cost), 4.0, 0.001
      assert List.last(issues).key == nil
    end

    test "a team sees the baseline of its own repositories, and agent pull requests of other teams are not human" do
      session("w", 2.0, %{"team.name" => "web"})
      session("k", 2.0, %{"team.name" => "api"})
      link("w", "#{@nx}/1909", %{"team.name" => "web"})
      link("k", "https://github.com/apache/kafka/pull/24399", %{"team.name" => "api"})
      store(1909, "agent")

      kafka = Enum.find(fixture("kafka_pulls.json"), &(&1["number"] == 24398))
      responses = %{pr: kafka, commits: [], reviews: [], files: [], check_runs: []}

      Outcomes.upsert([
        Outcomes.pull_request_attrs(kafka["html_url"], "apache/kafka", "human", responses)
      ])

      # The api team links nx#1903 after Geared read it as human.
      link("k", "#{@nx}/1903", %{"team.name" => "api"})
      Outcomes.mark_authors()

      web = Analytics.outcomes(%{@all | teams: ["web"]})
      assert Enum.map(web.rows, & &1.number) == [1909]
      assert web.human.prs == 2
      assert Analytics.outcomes(%{@all | teams: ["api"]}).human.prs == 3
    end
  end
end
