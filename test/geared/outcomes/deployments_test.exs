defmodule Geared.Outcomes.DeploymentsTest do
  # Recorded from the public GitHub API without a token: the default branch,
  # the GitHub Pages deployments, their statuses and the pull requests of
  # three commits of elixir-lang/elixir-lang.github.com, from November 2026.
  # José Valim pushed eea4063 and e4d0d57 to main without a pull request.
  # 329bb94 is the squash commit of pull request 1862.
  use Geared.DataCase, async: true

  @moduletag :pull_requests

  alias Geared.{Analytics, Ingest}
  alias Geared.Outcomes.{Deployment, Deployments, DirectDelivery}

  @repo "elixir-lang/elixir-lang.github.com"
  @fixtures "test/support/fixtures/github"
  @squash "329bb94fae0f4b1ffe19d3b44c3738aeb9bac6c6"
  @direct_old "e4d0d571d9a669cc1605a022739dea2d442a8c96"
  @direct_new "eea40630ecc09b2190ae145dae05fac8344c5a55"
  @first "6117f0ad2592f470993df22087deb84dd5c31c29"
  @all %{since: ~U[2026-11-01 00:00:00Z], until: ~U[2026-11-25 00:00:00Z], teams: :all}

  defp fixture(name), do: "#{@fixtures}/#{name}.json" |> File.read!() |> Jason.decode!()

  defp branch, do: fixture("elixir_site_commits")

  # The recorded deployments with the state from their recorded statuses.
  defp deployments do
    statuses = fixture("elixir_site_statuses")

    for {d, i} <- Enum.with_index(fixture("elixir_site_deployments")) do
      Map.merge(
        %{
          id: i,
          environment: d["environment"],
          sha: d["sha"],
          created_at: elem(DateTime.from_iso8601(d["created_at"]), 1)
        },
        Deployments.deployment_state(statuses["#{d["id"]}"])
      )
    end
  end

  defp deployed(sha), do: Enum.find(deployments(), &(&1.sha == sha))

  # An agent commit through the hook. Without `x-geared-head`, the row keeps
  # the short SHA from the output of `git commit`.
  defp commit(session, sha, opts \\ []) do
    headers = %{
      "x-geared-agent" => "claude_code",
      "x-geared-repo" => "https://github.com/#{@repo}"
    }

    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{sha}",
        "tool_input" => %{"command" => "git commit -m change"},
        "tool_response" => %{"stdout" => "[main #{String.slice(sha, 0, 7)}] change"}
      },
      if(opts[:head], do: Map.put(headers, "x-geared-head", sha), else: headers)
    )
  end

  test "the state of a deployment comes from its success status, also after it became inactive" do
    statuses = fixture("elixir_site_statuses")

    # The newest deployment.
    assert Deployments.deployment_state(statuses["7968206623"]) ==
             %{state: "success", succeeded_at: ~U[2026-11-21 19:24:59Z]}

    # GitHub marked it inactive when the next deployment succeeded.
    assert Deployments.deployment_state(statuses["7884825759"]) ==
             %{state: "inactive", succeeded_at: ~U[2026-11-18 13:36:44Z]}

    assert Deployments.deployment_state([]) == %{state: nil, succeeded_at: nil}
  end

  test "an environment is production when the setting names it, in any letter case" do
    assert Deployments.production?("Production", ["production"])
    refute Deployments.production?("github-pages", ["production"])
    assert Deployments.production?("github-pages", ["production", "GitHub-Pages"])
  end

  test "a commit on the default branch contains its ancestors in the listed period" do
    graph = Deployments.graph(branch())

    assert graph |> Deployments.contains(@direct_new) |> MapSet.to_list() |> Enum.sort() ==
             Enum.sort([@direct_new, @direct_old, @first])

    # The parent of the oldest listed commit is outside the list.
    assert Deployments.contains(graph, @first) == MapSet.new([@first])
    assert Deployments.contains(graph, "0000000") == MapSet.new()
  end

  test "each delivery reached production at the first successful deployment that contains it" do
    deliveries = for sha <- [@direct_old, @direct_new, @squash], do: %{sha: sha, reverted_at: nil}
    links = Deployments.link(deliveries, deployments(), Deployments.graph(branch()))

    assert links[@direct_old] == %{
             deployment_id: deployed(@direct_old).id,
             reached_at: ~U[2026-11-10 17:09:23Z],
             escape: nil,
             escaped_at: nil
           }

    assert links[@direct_new].reached_at == ~U[2026-11-18 13:36:44Z]
    assert links[@squash].reached_at == ~U[2026-11-21 10:12:31Z]
  end

  # GitHub Pages has no rollback and these deployments did not fail, so the
  # next tests change the state of recorded deployments or add one to an
  # older recorded SHA.
  test "a rollback to an older SHA marks the deliveries that it removed, and a deployment off the default branch marks nothing" do
    deliveries = for sha <- [@direct_old, @direct_new, @squash], do: %{sha: sha, reverted_at: nil}
    last = Enum.max_by(deployments(), & &1.created_at, DateTime)

    off_branch = %{
      last
      | id: 100,
        sha: "1111111111111111111111111111111111111111",
        created_at: DateTime.add(last.created_at, 600)
    }

    rollback = %{
      last
      | id: 101,
        sha: @direct_old,
        created_at: DateTime.add(last.created_at, 1200),
        succeeded_at: DateTime.add(last.created_at, 1260)
    }

    links =
      Deployments.link(
        deliveries,
        deployments() ++ [off_branch, rollback],
        Deployments.graph(branch())
      )

    assert links[@direct_old].escape == nil
    assert %{escape: "rolled_back", escaped_at: at, reached_at: %DateTime{}} = links[@direct_new]
    assert at == rollback.created_at
    assert links[@squash].escape == "rolled_back"
  end

  test "a failed deployment marks only the deliveries that it added, and a revert counts only after production" do
    failed = deployed(@squash)

    list =
      Enum.map(deployments(), fn d ->
        if d.id == failed.id, do: %{d | state: "failure", succeeded_at: nil}, else: d
      end)

    deliveries = [
      %{sha: @direct_old, reverted_at: ~U[2026-11-10 17:00:00Z]},
      %{sha: @direct_new, reverted_at: ~U[2026-11-22 08:00:00Z]},
      %{sha: @squash, reverted_at: nil}
    ]

    links = Deployments.link(deliveries, list, Deployments.graph(branch()))

    # Reverted before it reached production: caught before production.
    assert links[@direct_old].escape == nil
    assert %{escape: "reverted", escaped_at: ~U[2026-11-22 08:00:00Z]} = links[@direct_new]

    # The next deployment shipped it, so it reached production and escaped.
    assert %{escape: "failed_deployment", reached_at: ~U[2026-11-21 17:39:24Z]} = links[@squash]

    # The first deployment has no earlier success to compare with, so its
    # error marks nothing. The next deployment ships the commit.
    first = deployed(@first)

    first_failed =
      Enum.map(deployments(), fn d ->
        if d.id == first.id, do: %{d | state: "error", succeeded_at: nil}, else: d
      end)

    assert %{@first => %{escape: nil, reached_at: ~U[2026-11-10 17:09:23Z]}} =
             Deployments.link(
               [%{sha: @first, reverted_at: nil}],
               first_failed,
               Deployments.graph(branch())
             )
  end

  test "each environment has its own order, and the earliest result of all environments wins" do
    deliveries = [%{sha: @direct_new, reverted_at: nil}]

    # A second environment gets the same SHAs one hour later, and fails on
    # the deployment that adds the commit.
    later =
      for d <- deployments() do
        late = %{
          d
          | id: d.id + 100,
            environment: "production-eu",
            created_at: DateTime.add(d.created_at, 3600),
            succeeded_at: d.succeeded_at && DateTime.add(d.succeeded_at, 3600)
        }

        if d.sha == @direct_new, do: %{late | state: "failure", succeeded_at: nil}, else: late
      end

    links = Deployments.link(deliveries, deployments() ++ later, Deployments.graph(branch()))

    assert %{
             reached_at: ~U[2026-11-18 13:36:44Z],
             escape: "failed_deployment",
             escaped_at: escaped
           } = links[@direct_new]

    assert escaped == DateTime.add(deployed(@direct_new).created_at, 3600)
  end

  test "reverts come from the revert commits on the default branch" do
    assert %{"eaaff4cd30a839e7445bd8d4b9b913d31e2533af" => revert} =
             Deployments.reverts([fixture("lv_revert_commit")])

    assert revert.revert_sha == "6e5f11198f7ee645be5cabb4589d10576b59667b"
    assert revert.reverted_at == ~U[2024-11-17 18:55:04Z]
  end

  test "agent commits from the hook become direct deliveries, reach production and count in the overview" do
    # Session s-push pushed two commits to main, one with a short SHA only.
    # Session s-pr made a commit that GitHub links to pull request 1862.
    commit("s-push", @direct_old, head: true)
    commit("s-push", @direct_new)
    commit("s-pr", @squash, head: true)
    commit("s-pr", "abcdef1234567890abcdef1234567890abcdef12", head: true)

    commits = Geared.Outcomes.pending_commits(~U[2026-01-01 00:00:00Z])
    assert length(commits) == 4

    # The commit that is not on the default branch is not a candidate.
    candidates = Deployments.on_default_branch(commits, branch())

    assert candidates |> Enum.map(& &1.sha) |> Enum.sort() ==
             Enum.sort([@direct_old, @direct_new, @squash])

    pulls = %{
      @direct_old => fixture("elixir_site_pulls_e4d0d57"),
      @direct_new => fixture("elixir_site_pulls_eea4063"),
      @squash => fixture("elixir_site_pulls_329bb94")
    }

    assert Deployments.add_direct(@repo, Enum.map(candidates, &{&1, pulls[&1.sha]})) == 2

    assert [
             %{sha: @direct_old, session_id: "s-push", committed_at: ~U[2026-11-10 17:08:28Z]},
             %{sha: @direct_new, committed_at: ~U[2026-11-18 13:35:37Z]}
           ] = Repo.all(from d in DirectDelivery, order_by: d.committed_at)

    # The next sync does not ask GitHub again for the pull requests of a
    # direct push, also when the hook row has the short SHA.
    assert ~U[2026-01-01 00:00:00Z]
           |> Geared.Outcomes.pending_commits()
           |> Enum.map(& &1.sha)
           |> Enum.sort() == Enum.sort([@squash, "abcdef1234567890abcdef1234567890abcdef12"])

    # The pull request of the squash commit, as the outcomes sync stores it.
    [pr] = pulls[@squash]
    link_pr("s-pr", pr["html_url"])

    Geared.Fixtures.pull_request!(%{
      url: pr["html_url"],
      repo: @repo,
      number: pr["number"],
      state: "merged",
      opened_at: ~U[2026-11-21 09:00:00Z],
      merged_at: ~U[2026-11-21 10:11:48Z],
      merge_commit_sha: pr["merge_commit_sha"],
      synced_at: ~U[2026-11-22 00:00:00Z]
    })

    # Without the setting, GitHub Pages is not production.
    assert Deployments.put_deployments(@repo, fixture("elixir_site_deployments"), ["production"]) ==
             0

    assert Deployments.put_deployments(@repo, fixture("elixir_site_deployments"), [
             "production",
             "github-pages"
           ]) == 6

    statuses = fixture("elixir_site_statuses")
    for d <- Repo.all(Deployment), do: Deployments.put_state(d, statuses["#{d.github_id}"])
    Deployments.put_links(@repo, branch())

    assert Repo.all(
             from p in "delivery_production",
               order_by: p.reached_at,
               select: {p.sha, p.escape}
           ) == [{@direct_old, nil}, {@direct_new, nil}, {@squash, nil}]

    o = Analytics.overview(@all).total
    assert %{deliveries: 3, direct: 2, escape: +0.0} = o

    assert o.production == %{
             deliveries: 3,
             reached: 3,
             repos: [@repo],
             repos_without: []
           }

    assert o.escape_rules == %{production: 3, merge: 0}

    # The delivery page: the pushes reached production about 1 minute after
    # the commit. The pull request row has no commit SHAs, so it has no
    # first commit.
    d = Analytics.delivery(%{@all | until: ~U[2100-01-01 00:00:00Z]})

    assert d.production == [
             %{repo: @repo, deliveries: 3, direct: 2, deployed: true, reached: 3, escaped: 0}
           ]

    assert_in_delta d.lead_times.to_production, 61 / 3600, 0.0001
  end

  test "a repository without deployments keeps the merge rule for escape" do
    Repo.insert!(%DirectDelivery{
      repo: "acme/shop",
      sha: "c1",
      session_id: "s1",
      agent: "claude_code",
      committed_at: ~U[2026-11-20 10:00:00Z],
      checks: "failure",
      synced_at: ~U[2026-11-21 00:00:00Z]
    })

    Repo.insert!(%DirectDelivery{
      repo: "acme/shop",
      sha: "c2",
      session_id: "s1",
      agent: "claude_code",
      committed_at: ~U[2026-11-20 11:00:00Z],
      checks: "success",
      synced_at: ~U[2026-11-21 00:00:00Z]
    })

    o = Analytics.overview(@all).total

    assert %{deliveries: 2, direct: 2, escape: 0.5} = o
    assert o.escape_rules == %{production: 0, merge: 2}
    assert o.production == %{deliveries: 0, reached: 0, repos: [], repos_without: ["acme/shop"]}
  end

  defp link_pr(session, url) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-pr-#{session}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{"x-geared-agent" => "claude_code"}
    )
  end
end
