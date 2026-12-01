defmodule Geared.Outcomes.Deployments do
  @moduledoc """
  Deliveries without a pull request, GitHub deployments to production, and
  escapes from production.

  A delivery is an agent change that reached the default branch of its
  repository:

  - A merged agent pull request. Its SHA is the merge commit, which is the
    squash commit for a squash merge.
  - An agent commit from the hook that is on the default branch and that
    GitHub links to no pull request: a direct push. Each commit is one
    delivery.

  Rules:

  - A deployment is production when its environment is in the
    `:production_environments` setting (`GEARED_PRODUCTION_ENVIRONMENTS`,
    default `production`). Letter case does not matter. Geared does not use
    the `production_environment` flag of GitHub, because the deployer must
    set it, and Vercel does not.
  - A deployment succeeded when one of its statuses is `success`. The time of
    that status is the production time. GitHub marks a deployment `inactive`
    when a newer one succeeds, so the latest status is not enough.
  - A deployment contains a delivery when the delivery SHA is the deployment
    SHA or one of its ancestors on the default branch.
  - A delivery reached production at the first successful deployment of a
    production environment that contains it.
  - A delivery escaped when one of these happened first:
    - A successful deployment did not contain it, after an earlier
      successful deployment did: a rollback to an older SHA.
    - A failed deployment contained it, and the previous successful
      deployment did not.
    - A revert commit for it reached the default branch after it reached
      production.
  - Before the first successful deployment that Geared read, Geared does not
    know what was in production. A failed deployment there marks nothing.

  Requests on each sync, for each repository with an agent delivery in the
  last `days` days:

  - The commits of the default branch since the oldest delivery, at most
    1000 (10 requests). This one list gives three facts: which agent commits
    are on the default branch, the parents of each commit for the ancestry,
    and the revert commits. The compare API costs one request for each
    commit or pair. `branches-where-head` finds a commit only when it is the
    tip of a branch. GraphQL needs a token, so tests cannot read the public
    API with it.
  - `/commits/{sha}/pulls` once for each new agent commit on the default
    branch without a pull request link. An empty answer makes it a direct
    push.
  - The check runs of each direct push, until they finish.
  - The deployments of each production environment, newest first, at most
    300 (3 requests).
  - The statuses of each deployment, until it has a final state.
  """

  import Ecto.Query
  alias Geared.{Activity, Outcomes, Repo}
  alias Geared.Activity.Event
  alias Geared.Outcomes.{Deployment, DirectDelivery, GitHub, PullRequest}

  @final ~w(success failure error inactive)
  @revert ~r/This reverts commit ([0-9a-f]{40})/

  @doc """
  Finds direct pushes, reads production deployments and links them to the
  deliveries. Run it after `Geared.Outcomes.sync/1`, which links agent
  commits to pull requests and reads the merge commits. Options: `days`
  (90), how old a delivery can be. Needs a GitHub token.
  """
  def sync(opts \\ []) do
    if GitHub.token(),
      do: read(opts),
      else: %{
        repos: 0,
        direct: 0,
        deployments: 0,
        errors: [{:github, :no_token}],
        milliseconds: 0
      }
  end

  defp read(opts) do
    started = System.monotonic_time(:millisecond)
    since = DateTime.add(DateTime.utc_now(:second), -Keyword.get(opts, :days, 90) * 86_400)
    commits = since |> Outcomes.pending_commits() |> Enum.group_by(& &1.repo)
    prs = since |> merged_prs() |> Enum.group_by(& &1.repo)
    repos = Enum.uniq(Map.keys(commits) ++ Map.keys(prs))

    errors =
      repos
      |> Task.async_stream(
        &sync_repo(&1, Map.get(commits, &1, []), Map.get(prs, &1, [])),
        max_concurrency: 4,
        timeout: 300_000,
        ordered: false
      )
      |> Enum.flat_map(fn {:ok, errors} -> errors end)

    Activity.broadcast("github")

    %{
      repos: length(repos),
      direct: Repo.aggregate(DirectDelivery, :count),
      deployments: Repo.aggregate(Deployment, :count),
      errors: errors,
      milliseconds: System.monotonic_time(:millisecond) - started
    }
  end

  defp sync_repo(repo, commits, prs) do
    since =
      (Enum.map(commits, & &1.time) ++ Enum.map(prs, & &1.time))
      |> Enum.min(DateTime)
      |> DateTime.add(-86_400)

    case branch_commits(repo, since) do
      {:ok, branch} ->
        errors = find_direct(repo, commits, branch)
        put_reverts(repo, branch)
        errors = errors ++ follow_checks(repo) ++ read_deployments(repo, since)
        put_links(repo, branch)
        errors

      {:error, reason} ->
        [{repo, reason}]
    end
  end

  defp find_direct(repo, commits, branch) do
    stored =
      from(d in DirectDelivery, where: d.repo == ^repo, select: d.sha)
      |> Repo.all()
      |> MapSet.new()

    answers =
      commits
      |> on_default_branch(branch)
      |> Enum.reject(&MapSet.member?(stored, &1.sha))
      |> Enum.map(&{&1, pulls(repo, &1.sha)})

    add_direct(repo, for({c, {:ok, prs}} <- answers, do: {c, prs}))
    for {c, {:error, reason}} <- answers, do: {c.sha, reason}
  end

  defp follow_checks(repo) do
    from(d in DirectDelivery,
      where: d.repo == ^repo and (is_nil(d.checks) or d.checks == "pending")
    )
    |> Repo.all()
    |> Enum.flat_map(fn d ->
      case check_runs(repo, d.sha) do
        {:ok, runs} ->
          put_checks(d, runs)
          []

        {:error, reason} ->
          [{d.sha, reason}]
      end
    end)
  end

  defp read_deployments(repo, since) do
    names = production_environments()

    list_errors =
      Enum.flat_map(names, fn name ->
        case deployments(repo, name) do
          {:ok, list} ->
            list
            |> Enum.filter(&(DateTime.compare(time(&1["created_at"]), since) != :lt))
            |> then(&put_deployments(repo, &1, names))

            []

          {:error, reason} ->
            [{repo, reason}]
        end
      end)

    status_errors =
      from(d in Deployment, where: d.repo == ^repo and (is_nil(d.state) or d.state not in @final))
      |> Repo.all()
      |> Enum.flat_map(fn d ->
        case statuses(repo, d.github_id) do
          {:ok, statuses} ->
            put_state(d, statuses)
            []

          {:error, reason} ->
            [{"#{repo} deployment #{d.github_id}", reason}]
        end
      end)

    list_errors ++ status_errors
  end

  ## Requests

  @doc "The commits of the default branch since a time, newest first, at most 1000."
  def branch_commits(repo, since),
    do: GitHub.get_all("/repos/#{repo}/commits", [since: DateTime.to_iso8601(since)], 1000)

  @doc "The pull requests that contain a commit. GitHub answers `[]` for a direct push."
  def pulls(repo, sha), do: GitHub.get("/repos/#{repo}/commits/#{sha}/pulls")

  @doc "The check runs on a commit."
  def check_runs(repo, sha) do
    with {:ok, %{"check_runs" => runs}} <-
           GitHub.get("/repos/#{repo}/commits/#{sha}/check-runs", per_page: 100),
         do: {:ok, runs}
  end

  @doc "The deployments of one environment, newest first. GitHub matches the name without regard to case."
  def deployments(repo, environment, max \\ 300),
    do: GitHub.get_all("/repos/#{repo}/deployments", [environment: environment], max)

  @doc "The statuses of a deployment, newest first."
  def statuses(repo, github_id),
    do: GitHub.get_all("/repos/#{repo}/deployments/#{github_id}/statuses", [], 100)

  ## Rules

  @doc "Whether an environment counts as production: its name is in `names`, in any letter case."
  def production?(environment, names) do
    String.downcase(environment || "") in Enum.map(names, &String.downcase/1)
  end

  @doc "The environment names that count as production, from the settings."
  def production_environments,
    do: Application.get_env(:geared, :production_environments, ["production"])

  @doc """
  The latest state of a deployment and the time of its success status, from
  its statuses, newest first.
  """
  def deployment_state(statuses) do
    success = Enum.find(statuses, &(&1["state"] == "success"))

    %{
      state: (List.first(statuses) || %{})["state"],
      succeeded_at: success && time(success["created_at"])
    }
  end

  @doc """
  The agent commits that are on the default branch, with the full SHA and
  the committer date there. A hook row can have a short SHA, so a commit
  matches by prefix. When two sessions report the same commit, the first
  one keeps it.
  """
  def on_default_branch(agent_commits, branch) do
    for c <- Enum.sort_by(agent_commits, & &1.time, DateTime),
        b <- branch,
        String.starts_with?(b["sha"], c.sha) do
      Map.merge(c, %{
        sha: b["sha"],
        committed_at: time(get_in(b, ["commit", "committer", "date"]))
      })
    end
    |> Enum.uniq_by(& &1.sha)
  end

  @doc "The revert commits of a commit list: the reverted SHA, the revert SHA and its time."
  def reverts(branch) do
    for c <- branch,
        [_, sha] <- Regex.scan(@revert, get_in(c, ["commit", "message"]) || ""),
        into: %{} do
      {sha,
       %{revert_sha: c["sha"], reverted_at: time(get_in(c, ["commit", "committer", "date"]))}}
    end
  end

  @doc "The parents of each commit of a commit list."
  def graph(branch),
    do: Map.new(branch, &{&1["sha"], Enum.map(&1["parents"], fn p -> p["sha"] end)})

  @doc "The SHAs that a commit contains: itself and its ancestors in the graph."
  def contains(graph, head), do: walk([head], graph, MapSet.new())

  defp walk([], _graph, seen), do: seen

  defp walk([sha | rest], graph, seen) do
    case graph do
      %{^sha => parents} ->
        if MapSet.member?(seen, sha),
          do: walk(rest, graph, seen),
          else: walk(parents ++ rest, graph, MapSet.put(seen, sha))

      _not_listed ->
        walk(rest, graph, seen)
    end
  end

  @doc """
  Links deliveries (`%{sha, reverted_at}`) to deployments, with the rules in
  the module doc. A deployment whose SHA is not in the graph is not on the
  default branch in the listed period, so it is left out. Each environment
  has its own order of deployments.

  Returns a map from delivery SHA to `deployment_id`, `reached_at`, `escape`
  and `escaped_at`. A delivery without a deployment or escape is not in it.
  """
  def link(deliveries, deployments, graph) do
    shas = MapSet.new(deliveries, & &1.sha)

    deployments
    |> Enum.filter(&Map.has_key?(graph, &1.sha))
    |> Enum.group_by(& &1.environment)
    |> Enum.map(fn {_env, list} -> timeline(list, shas, graph) end)
    |> Enum.reduce(%{}, &Map.merge(&2, &1, fn _sha, a, b -> earliest(a, b) end))
    |> add_reverts(deliveries)
  end

  # `live` is what the last successful deployment contains, or nil before
  # the first one.
  defp timeline(deployments, shas, graph) do
    deployments
    |> Enum.sort_by(& &1.created_at, DateTime)
    |> Enum.reduce({nil, %{}}, fn d, {live, links} ->
      shipped = graph |> contains(d.sha) |> MapSet.intersection(shas)
      before = live || MapSet.new()

      cond do
        d.succeeded_at ->
          links =
            links
            |> reach(MapSet.difference(shipped, before), d)
            |> escape(MapSet.difference(before, shipped), "rolled_back", d.created_at)

          {shipped, links}

        d.state in ["failure", "error"] and live != nil ->
          {live,
           escape(links, MapSet.difference(shipped, live), "failed_deployment", d.created_at)}

        true ->
          {live, links}
      end
    end)
    |> elem(1)
  end

  @empty %{deployment_id: nil, reached_at: nil, escape: nil, escaped_at: nil}

  defp reach(links, shas, d) do
    Enum.reduce(shas, links, fn sha, links ->
      Map.update(links, sha, %{@empty | deployment_id: d.id, reached_at: d.succeeded_at}, fn
        %{reached_at: nil} = l -> %{l | deployment_id: d.id, reached_at: d.succeeded_at}
        l -> l
      end)
    end)
  end

  defp escape(links, shas, reason, at) do
    Enum.reduce(shas, links, fn sha, links ->
      Map.update(links, sha, %{@empty | escape: reason, escaped_at: at}, fn
        %{escape: nil} = l -> %{l | escape: reason, escaped_at: at}
        l -> l
      end)
    end)
  end

  defp add_reverts(links, deliveries) do
    Enum.reduce(deliveries, links, fn d, links ->
      case links[d.sha] do
        %{reached_at: %DateTime{} = reached, escape: nil} = l when d.reverted_at != nil ->
          if DateTime.after?(d.reverted_at, reached),
            do: Map.put(links, d.sha, %{l | escape: "reverted", escaped_at: d.reverted_at}),
            else: links

        _other ->
          links
      end
    end)
  end

  defp earliest(a, b) do
    r = Enum.min_by([a, b], & &1.reached_at, &earlier?/2)
    e = Enum.min_by([a, b], & &1.escaped_at, &earlier?/2)
    %{r | escape: e.escape, escaped_at: e.escaped_at}
  end

  defp earlier?(nil, _b), do: false
  defp earlier?(_a, nil), do: true
  defp earlier?(a, b), do: DateTime.compare(a, b) != :gt

  ## Storage

  # Merged agent pull requests: the pull request rows with a session link.
  defp merged_prs(since) do
    from(p in PullRequest,
      where: p.state == "merged" and p.merged_at >= ^since and not is_nil(p.merge_commit_sha),
      where:
        p.url in subquery(
          from e in Event, where: e.kind == "pull_request", select: fragment("?->>'url'", e.data)
        ),
      select: %{
        repo: p.repo,
        sha: p.merge_commit_sha,
        reverted_at: p.reverted_at,
        time: p.merged_at
      }
    )
    |> Repo.all()
  end

  @doc """
  Stores the direct pushes of a repository. `answers` is a list of
  `{commit, pulls}`, with each commit from `on_default_branch/2` and the
  answer of `pulls/2`. A commit without pull requests is a direct push.
  Returns the number of new rows.
  """
  def add_direct(repo, answers) do
    now = DateTime.utc_now(:second)

    rows =
      for {c, []} <- answers do
        %{
          repo: repo,
          sha: c.sha,
          session_id: c.session_id,
          agent: c.agent,
          committed_at: c.committed_at,
          synced_at: now
        }
      end

    {count, _} =
      Repo.insert_all(DirectDelivery, rows, on_conflict: :nothing, conflict_target: [:repo, :sha])

    count
  end

  @doc "Stores the result of the check runs on a direct push."
  def put_checks(delivery, runs),
    do: delivery |> Ecto.Changeset.change(checks: Outcomes.checks(runs)) |> Repo.update!()

  @doc "Marks the direct pushes of a repository that a commit in `branch` reverts."
  def put_reverts(repo, branch) do
    reverts = reverts(branch)

    for d <- Repo.all(from d in DirectDelivery, where: d.repo == ^repo and is_nil(d.reverted_at)),
        r = reverts[d.sha] do
      d |> Ecto.Changeset.change(r) |> Repo.update!()
    end
  end

  @doc "Stores the production deployments of a GitHub deployment list. Returns the number of new rows."
  def put_deployments(repo, list, names) do
    now = DateTime.utc_now(:second)

    rows =
      for d <- list, production?(d["environment"], names) do
        %{
          repo: repo,
          github_id: d["id"],
          environment: d["environment"],
          sha: d["sha"],
          created_at: time(d["created_at"]),
          synced_at: now
        }
      end

    {count, _} =
      Repo.insert_all(Deployment, rows,
        on_conflict: :nothing,
        conflict_target: [:repo, :github_id]
      )

    count
  end

  @doc "Stores the state of a deployment from its statuses."
  def put_state(deployment, statuses) do
    deployment
    |> Ecto.Changeset.change(
      Map.put(deployment_state(statuses), :synced_at, DateTime.utc_now(:second))
    )
    |> Repo.update!()
  end

  @doc """
  Links the deliveries of a repository to its stored deployments, with the
  ancestry from `branch`, and stores the result in `delivery_production`.
  """
  def put_links(repo, branch) do
    deliveries =
      from(p in PullRequest,
        where: p.repo == ^repo and p.author_kind == "agent" and p.state == "merged",
        where: not is_nil(p.merge_commit_sha),
        select: %{sha: p.merge_commit_sha, reverted_at: p.reverted_at}
      )
      |> Repo.all()
      |> Kernel.++(
        Repo.all(
          from d in DirectDelivery,
            where: d.repo == ^repo,
            select: %{sha: d.sha, reverted_at: d.reverted_at}
        )
      )

    deployments = Repo.all(from d in Deployment, where: d.repo == ^repo)

    rows =
      for {sha, l} <- link(deliveries, deployments, graph(branch)),
          do: Map.merge(l, %{repo: repo, sha: sha})

    Repo.insert_all("delivery_production", rows,
      on_conflict: {:replace, [:deployment_id, :reached_at, :escape, :escaped_at]},
      conflict_target: [:repo, :sha]
    )
  end

  @doc """
  Whether a delivery escaped. A repository in `deploy_repos` uses the
  production rule, the result of `link/3`. The other repositories use the
  merge rule: reverted on the default branch, or failed checks on the merge
  commit or the pushed commit.
  """
  def escaped?(delivery, deploy_repos), do: escape(delivery, deploy_repos) != nil

  @doc """
  Why a delivery escaped, by the rule of `escaped?/2`: `:reverted`,
  `:checks_failed`, `:rolled_back` or `:failed_deployment`. Nil when it
  did not escape. A revert wins over failed checks.
  """
  def escape(delivery, deploy_repos) do
    cond do
      MapSet.member?(deploy_repos, delivery.repo) -> production_escape(delivery.escape)
      delivery.reverted_at != nil -> :reverted
      delivery.checks == "failure" -> :checks_failed
      true -> nil
    end
  end

  defp production_escape(nil), do: nil
  defp production_escape("reverted"), do: :reverted
  defp production_escape("rolled_back"), do: :rolled_back
  defp production_escape("failed_deployment"), do: :failed_deployment

  @doc "The repositories with at least one successful production deployment."
  def deploy_repos do
    from(d in Deployment, where: not is_nil(d.succeeded_at), distinct: true, select: d.repo)
    |> Repo.all()
    |> MapSet.new()
  end

  defp time(nil), do: nil

  defp time(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    DateTime.truncate(dt, :second)
  end
end
