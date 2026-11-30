defmodule Geared.Outcomes do
  @moduledoc """
  Links agent sessions to pull requests, and reads the outcome of each
  linked pull request from GitHub.

  A link is an activity event with kind `pull_request`, one for each
  session and pull request. Links come from two sources:

  - The output of `gh pr create` that an agent hook sends (`Geared.Ingest.Hook`).
  - A commit that an agent hook reports. The sync asks GitHub which pull
    requests contain the commit.

  `sync/1` reads the linked pull requests, and the human pull requests in
  the same repositories for a baseline. A human pull request is one that no
  agent session is linked to. Pull requests that bots open are left out. A
  merged pull request is not read again. A closed one is, because it can be
  reopened.
  """

  import Ecto.Query
  alias Geared.{Activity, Repo}
  alias Geared.Activity.Event
  alias Geared.Outcomes.{GitHub, PullRequest, Signals}

  @list_max 300
  @human_cap 30
  @ci_commits 5

  @doc """
  Finds the pull requests of agent commits, then reads the linked pull
  requests and the human baseline. Options: `days` (30), how old an agent
  commit or a human pull request can be. Needs a GitHub token.

  The baseline reads are bounded for each repository: at most
  #{div(@list_max, 100)} pages of the pull request list, and at most
  #{@human_cap} human pull requests for each sync.
  """
  def sync(opts \\ []) do
    if GitHub.token(), do: read(opts), else: no_token()
  end

  defp no_token do
    %{
      linked: 0,
      commit_links: 0,
      fetched: 0,
      humans: 0,
      capped: [],
      errors: [{:github, :no_token}],
      milliseconds: 0
    }
  end

  defp read(opts) do
    started = System.monotonic_time(:millisecond)
    since = DateTime.add(DateTime.utc_now(), -Keyword.get(opts, :days, 30) * 86_400)

    {commit_links, commit_errors} = commit_links(since)
    links_inserted = Activity.insert(Event, commit_links)

    linked = linked()
    linked_urls = MapSet.new(linked, & &1["url"])
    known = known_states()
    {humans, capped, list_errors} = human_targets(linked, linked_urls, known, since)

    targets =
      for(pr <- linked, not done?(known[pr["url"]]), do: Map.put(pr, "kind", "agent")) ++
        humans

    results =
      targets
      |> Task.async_stream(&fetch/1,
        max_concurrency: 4,
        timeout: 300_000,
        on_timeout: :kill_task,
        zip_input_on_exit: true,
        ordered: false
      )
      |> Enum.map(fn
        {:ok, result} -> result
        {:exit, {target, reason}} -> {:error, target["url"], {:exit, reason}}
      end)

    fetched = for {:ok, attrs} <- results, do: attrs
    upsert(fetched)
    mark_authors()
    survival_errors = measure_survival() ++ follow_up()
    Activity.broadcast("github")

    %{
      linked: length(linked),
      commit_links: links_inserted,
      fetched: length(fetched),
      humans: Enum.count(fetched, &(&1.author_kind == "human")),
      capped: capped,
      errors:
        commit_errors ++
          list_errors ++
          for({:error, url, reason} <- results, do: {url, reason}) ++ survival_errors,
      milliseconds: System.monotonic_time(:millisecond) - started
    }
  end

  # The human pull requests to read, from the list of each repository that
  # has agent pull requests. Returns `{targets, capped repositories, errors}`.
  defp human_targets(linked, linked_urls, known, since) do
    params = [state: "all", sort: "created", direction: "desc"]

    linked
    |> Enum.map(& &1["repo"])
    |> Enum.uniq()
    |> Enum.reduce({[], [], []}, fn repo, {targets, capped, errors} ->
      case GitHub.get_all("/repos/#{repo}/pulls", params, @list_max) do
        {:ok, listed} ->
          {picked, cut?} = baseline_targets(repo, listed, linked_urls, known, since, @human_cap)
          {targets ++ picked, if(cut?, do: [repo | capped], else: capped), errors}

        {:error, reason} ->
          {targets, capped, [{repo, reason} | errors]}
      end
    end)
  end

  @doc """
  Whether Geared has all it needs of a stored pull request: it is merged
  and was read with the verification signals. A merged pull request that
  Geared read before it kept the signals (`test_files` is nil) is read
  once more. `known` is nil for a pull request that Geared never read.
  """
  def done?(%{state: "merged", test_files: tests}) when is_boolean(tests), do: true
  def done?(_known), do: false

  @doc """
  Picks the human pull requests of a repository to read, at most `cap`:

  - From the list: human pull requests opened since `since` that are not
    `done?/1`.
  - From `known` (the stored pull requests by URL): the human pull
    requests of the repository that were open at the last read, also when
    they are older than `since`. So a merge after the window is not lost.

  Pull requests that Geared never read come first. Returns
  `{targets, cut?}`, where `cut?` says that the cap left some out.
  """
  def baseline_targets(repo, listed, linked_urls, known, since, cap) do
    from_list =
      for pr <- listed,
          Signals.author_kind(pr, linked_urls) == "human",
          DateTime.compare(time(pr["created_at"]), since) != :lt,
          not done?(known[pr["html_url"]]),
          do: {pr["html_url"], pr["number"]}

    stored =
      for {url, k} <- known,
          k.author_kind == "human" and k.repo == repo and k.state == "open",
          do: {url, k.number}

    candidates =
      (from_list ++ stored)
      |> Enum.uniq_by(&elem(&1, 0))
      |> Enum.sort_by(&Map.has_key?(known, elem(&1, 0)))
      |> Enum.map(fn {url, number} ->
        %{"url" => url, "repo" => repo, "number" => number, "kind" => "human"}
      end)

    {Enum.take(candidates, cap), length(candidates) > cap}
  end

  @doc """
  Sets every stored pull request to "agent" when a session is linked to
  it, else "human". A pull request can get a link after Geared read it.
  """
  def mark_authors do
    linked =
      from(e in Event, where: e.kind == "pull_request", select: fragment("?->>'url'", e.data))

    Repo.update_all(
      from(p in PullRequest, where: p.url in subquery(linked) and p.author_kind != "agent"),
      set: [author_kind: "agent"]
    )

    Repo.update_all(
      from(p in PullRequest, where: p.url not in subquery(linked) and p.author_kind != "human"),
      set: [author_kind: "human"]
    )
  end

  @survival_ages [0, 7, 30, 90]
  @survival_files 100

  @doc """
  Counts the added lines of each merged pull request that are still in the
  default branch, at fixed ages after the merge: #{inspect(@survival_ages)}
  days. Each age is measured once and kept in `pull_request_survival`, so
  the survival curve shows how code decays.

  Git blame gives each line of a file to the commit that last changed it. A
  line survives when that commit is a commit of the pull request or its
  merge commit, which is the squash commit for a squash merge. A moved or
  reformatted line counts as removed. A pull request that changes more than
  #{@survival_files} files is not measured, because each file costs one blame
  request. Returns the errors.
  """
  def measure_survival do
    now = DateTime.utc_now(:second)

    done =
      from(s in "pull_request_survival", select: {s.pull_request_id, s.age_days})
      |> Repo.all()
      |> MapSet.new()

    from(p in PullRequest,
      where: p.state == "merged" and p.additions > 0 and not is_nil(p.merged_at),
      where: p.changed_files <= @survival_files,
      where: p.merged_at > ^DateTime.add(now, -120 * 86_400)
    )
    |> Repo.all()
    |> Enum.flat_map(fn pr ->
      age = div(DateTime.diff(now, pr.merged_at), 86_400)
      due = @survival_ages |> Enum.filter(&(&1 <= age)) |> List.last()
      if due && not MapSet.member?(done, {pr.id, due}), do: [{pr, due}], else: []
    end)
    |> Task.async_stream(fn {pr, age} -> {age, survival(pr)} end,
      max_concurrency: 4,
      timeout: 300_000,
      on_timeout: :kill_task,
      zip_input_on_exit: true,
      ordered: false
    )
    |> Enum.flat_map(fn
      {:exit, {{pr, _age}, reason}} ->
        [{pr.url, {:exit, reason}}]

      {:ok, {age, {:ok, pr, lines}}} ->
        lines = min(lines, pr.additions)

        Repo.insert_all(
          "pull_request_survival",
          [%{pull_request_id: pr.id, age_days: age, surviving_lines: lines, checked_at: now}],
          on_conflict: :nothing
        )

        pr
        |> Ecto.Changeset.change(surviving_lines: lines, survival_checked_at: now)
        |> Repo.update!()

        []

      {:ok, {_age, {:error, pr, reason}}} ->
        [{pr.url, reason}]
    end)
  end

  @doc """
  Checks what happened after the merge, for pull requests merged in the last
  90 days: the result of the checks on the merge commit, and a revert on the
  default branch. A revert commit says "This reverts commit <sha>", and in a
  squash merge that SHA is the merge commit. Returns the errors.
  """
  def follow_up do
    since = DateTime.add(DateTime.utc_now(), -90 * 86_400)

    merged =
      from(p in PullRequest, where: p.state == "merged" and p.merged_at > ^since)
      |> Repo.all()

    check_errors =
      merged
      |> Enum.filter(&(&1.merge_commit_sha && &1.merge_checks in [nil, "pending"]))
      |> Enum.flat_map(fn pr ->
        case GitHub.get("/repos/#{pr.repo}/commits/#{pr.merge_commit_sha}/check-runs",
               per_page: 100
             ) do
          {:ok, %{"check_runs" => runs}} ->
            pr |> Ecto.Changeset.change(merge_checks: checks(runs)) |> Repo.update!()
            []

          {:error, reason} ->
            [{pr.url, reason}]
        end
      end)

    revert_errors =
      merged
      |> Enum.reject(& &1.reverted_at)
      |> Enum.group_by(& &1.repo)
      |> Enum.flat_map(fn {repo, prs} -> find_reverts(repo, prs) end)

    check_errors ++ revert_errors
  end

  @doc false
  def checks([]), do: "none"

  def checks(runs) do
    conclusions = Enum.map(runs, &{&1["status"], &1["conclusion"]})

    cond do
      Enum.any?(conclusions, fn {_, c} -> c in ["failure", "timed_out", "cancelled"] end) ->
        "failure"

      Enum.any?(conclusions, fn {s, _} -> s != "completed" end) ->
        "pending"

      true ->
        "success"
    end
  end

  @revert ~r/This reverts commit ([0-9a-f]{40})/

  defp find_reverts(repo, prs) do
    since = prs |> Enum.map(& &1.merged_at) |> Enum.min(DateTime) |> DateTime.to_iso8601()

    case GitHub.get_all("/repos/#{repo}/commits", [since: since], 1000) do
      {:ok, commits} ->
        for {pr, changes} <- reverts(commits, prs) do
          pr |> Ecto.Changeset.change(changes) |> Repo.update!()
        end

        []

      {:error, reason} ->
        [{repo, reason}]
    end
  end

  @doc """
  The pull requests that a commit on the default branch reverts, as
  `{pull_request, %{reverted_at, revert_sha}}`. A revert names the merge
  commit or a commit of the pull request.
  """
  def reverts(commits, prs) do
    by_sha =
      for pr <- prs, sha <- [pr.merge_commit_sha | pr.commit_shas], sha, into: %{}, do: {sha, pr}

    for c <- commits,
        [_, sha] <- Regex.scan(@revert, get_in(c, ["commit", "message"]) || ""),
        pr = by_sha[sha] do
      {pr, %{reverted_at: time(get_in(c, ["commit", "committer", "date"])), revert_sha: c["sha"]}}
    end
  end

  @blame """
  query($owner: String!, $name: String!, $path: String!) {
    repository(owner: $owner, name: $name) {
      object(expression: "HEAD") {
        ... on Commit {
          blame(path: $path) { ranges { startingLine endingLine commit { oid } } }
        }
      }
    }
  }
  """

  defp survival(pr) do
    [owner, name] = String.split(pr.repo, "/", parts: 2)
    shas = MapSet.new([pr.merge_commit_sha | pr.commit_shas])

    with {:ok, files} <- GitHub.get_all("/repos/#{pr.repo}/pulls/#{pr.number}/files", [], 3000) do
      files
      |> Enum.filter(&(&1["additions"] > 0 and &1["status"] != "removed"))
      |> Enum.reduce_while({:ok, pr, 0}, fn file, {:ok, pr, total} ->
        case GitHub.graphql(@blame, %{owner: owner, name: name, path: file["filename"]}) do
          # A file that is no longer in the default branch has no ranges.
          {:ok, data} -> {:cont, {:ok, pr, total + blamed_lines(data, shas)}}
          {:error, reason} -> {:halt, {:error, pr, reason}}
        end
      end)
    else
      {:error, reason} -> {:error, pr, reason}
    end
  end

  @doc false
  def blamed_lines(data, shas) do
    (get_in(data, ["repository", "object", "blame", "ranges"]) || [])
    |> Enum.filter(&MapSet.member?(shas, get_in(&1, ["commit", "oid"])))
    |> Enum.sum_by(&(&1["endingLine"] - &1["startingLine"] + 1))
  end

  @doc "The time of the last pull request that a GitHub sync stored, or nil."
  def last_synced_at, do: Repo.one(from p in PullRequest, select: max(p.synced_at))

  @doc """
  What the outcome numbers can show: `:no_token` without a GitHub token,
  `:no_links` when no agent pull request is linked yet, else `:ok`.
  """
  def status do
    cond do
      is_nil(GitHub.token()) -> :no_token
      not Repo.exists?(from e in Event, where: e.kind == "pull_request") -> :no_links
      true -> :ok
    end
  end

  @doc "The linked pull requests: url, repo and number."
  def linked do
    from(e in Event,
      where: e.kind == "pull_request",
      distinct: true,
      select: %{
        "url" => fragment("?->>'url'", e.data),
        "repo" => fragment("?->>'repo'", e.data),
        "number" => fragment("(?->>'number')::int", e.data)
      }
    )
    |> Repo.all()
  end

  defp known_states do
    from(p in PullRequest,
      select:
        {p.url,
         %{
           state: p.state,
           test_files: p.test_files,
           repo: p.repo,
           number: p.number,
           author_kind: p.author_kind
         }}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Reads one pull request from GitHub: the pull request, its commits,
  reviews and files, and the check runs of its last #{@ci_commits} commits.
  Returns `{:ok, attrs}` or `{:error, url, reason}`. A token without the
  Checks permission cannot read check runs, so a failed check run read
  leaves only the CI result unknown.
  """
  def fetch(%{"url" => url, "repo" => repo, "number" => number, "kind" => kind}) do
    path = "/repos/#{repo}/pulls/#{number}"

    with {:ok, pr} <- GitHub.get(path),
         {:ok, commits} <- GitHub.get_all(path <> "/commits", [], 250),
         {:ok, reviews} <- GitHub.get_all(path <> "/reviews", [], 300),
         {:ok, files} <- GitHub.get_all(path <> "/files", [], 300) do
      runs = check_runs(repo, commits)
      responses = %{pr: pr, commits: commits, reviews: reviews, files: files, check_runs: runs}
      {:ok, pull_request_attrs(url, repo, kind, responses)}
    else
      {:error, reason} -> {:error, url, reason}
    end
  end

  # The check runs of the last commits, or nil when GitHub does not give them.
  defp check_runs(repo, commits) do
    commits
    |> Enum.take(-@ci_commits)
    |> Enum.reduce_while([], fn %{"sha" => sha}, acc ->
      case GitHub.get("/repos/#{repo}/commits/#{sha}/check-runs", per_page: 100) do
        {:ok, %{"check_runs" => runs}} -> {:cont, acc ++ runs}
        _other -> {:halt, nil}
      end
    end)
  end

  @doc """
  The row of a pull request, from the GitHub responses that `fetch/1`
  reads: `pr`, `commits`, `reviews`, `files` and `check_runs` (nil when
  GitHub did not give them).
  """
  def pull_request_attrs(url, repo, kind, %{pr: pr, commits: commits, reviews: reviews} = r) do
    url
    |> attrs(repo, pr, commits)
    |> Map.merge(review_attrs(reviews))
    |> Map.merge(%{
      author_kind: kind,
      test_files: Signals.test_files?(r.files),
      ci_failed: if(r.check_runs, do: Signals.ci_failed?(r.check_runs, time(pr["merged_at"]))),
      rubber_stamp: Signals.rubber_stamp?(pr, reviews, commits),
      issue_keys: Signals.issue_keys(repo, pr["title"], pr["body"], get_in(pr, ["head", "ref"]))
    })
  end

  defp attrs(url, repo, pr, commits) do
    %{
      url: url,
      repo: repo,
      number: pr["number"],
      title: pr["title"],
      state: if(pr["merged_at"], do: "merged", else: pr["state"]),
      draft: pr["draft"] == true,
      author: get_in(pr, ["user", "login"]),
      opened_at: time(pr["created_at"]),
      merged_at: time(pr["merged_at"]),
      closed_at: time(pr["closed_at"]),
      additions: pr["additions"],
      deletions: pr["deletions"],
      changed_files: pr["changed_files"],
      merge_commit_sha: pr["merge_commit_sha"],
      commit_shas: Enum.map(commits, & &1["sha"]),
      commits_after_open: commits_after_open(commits, time(pr["created_at"])),
      synced_at: DateTime.utc_now(:second)
    }
  end

  # Review submissions: approvals, change requests and comments.
  defp review_attrs(reviews) do
    submitted = Enum.filter(reviews, & &1["submitted_at"])

    %{
      reviews: length(submitted),
      reviewers:
        submitted
        |> Enum.map(&get_in(&1, ["user", "login"]))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq(),
      first_review_at:
        submitted |> Enum.map(&time(&1["submitted_at"])) |> Enum.min(DateTime, fn -> nil end),
      changes_requested: Enum.count(submitted, &(&1["state"] == "CHANGES_REQUESTED"))
    }
  end

  # A commit after the pull request was opened is a round of rework. The
  # committer date is when the commit was made in its current form.
  defp commits_after_open(_commits, nil), do: nil

  defp commits_after_open(commits, opened) do
    Enum.count(commits, fn c ->
      case time(get_in(c, ["commit", "committer", "date"])) do
        nil -> false
        date -> DateTime.compare(date, opened) == :gt
      end
    end)
  end

  @doc """
  Inserts or replaces pull request rows from `pull_request_attrs/4`. The
  first link columns are not in the attributes, so they stay.
  """
  def upsert(rows) do
    fields = rows |> List.first(%{}) |> Map.keys() |> Kernel.--([:url])

    # Two syncs at the same time (the scheduled sync and the button) lock
    # the rows in the same order, so they wait for each other and do not
    # deadlock.
    result =
      Repo.insert_all(PullRequest, Enum.sort_by(rows, & &1.url),
        on_conflict: {:replace, fields},
        conflict_target: :url
      )

    refresh_first_links(Enum.map(rows, & &1.url))
    result
  end

  @doc """
  Stores the first link of the pull requests with these URLs: the session,
  agent and time of the earliest `pull_request` event. The link can arrive
  before or after the pull request row, so `Geared.Activity.insert/3` and
  `upsert/1` both call this function. A stored link changes only to an
  earlier one, so a link with an earlier time that arrives later wins.
  """
  def refresh_first_links([]), do: :ok

  def refresh_first_links(urls) do
    Repo.query!(
      """
      UPDATE pull_requests p
      SET first_session_id = l.session_id, first_agent = l.agent, first_linked_at = l.time
      FROM (
        SELECT DISTINCT ON (data->>'url') data->>'url' AS url, session_id, agent, time
        FROM events WHERE kind = 'pull_request' AND data->>'url' = ANY($1)
        ORDER BY data->>'url', time, id
      ) l
      WHERE p.url = l.url AND (p.first_linked_at IS NULL OR l.time < p.first_linked_at)
      """,
      [Enum.uniq(urls)]
    )

    :ok
  end

  # Agent commits without a pull request yet, and the pull requests that
  # GitHub knows for each one. Returns `{links, errors}`.
  defp commit_links(since) do
    since
    |> pending_commits()
    |> Task.async_stream(&commit_prs/1, max_concurrency: 4, timeout: 60_000, ordered: false)
    |> Enum.map(fn {:ok, result} -> result end)
    |> then(fn results ->
      {for({:ok, links} <- results, link <- links, do: link),
       for({:error, sha, reason} <- results, do: {sha, reason})}
    end)
  end

  @doc """
  Agent commits since `since` that no pull request link has yet and that
  are not a direct push (`Geared.Outcomes.DirectDelivery`). A direct push
  stores the full SHA, and a hook row can have a short one.
  """
  def pending_commits(since) do
    linked =
      from(e in Event,
        where: e.kind == "pull_request" and not is_nil(fragment("?->>'sha'", e.data)),
        select: fragment("?->>'sha'", e.data)
      )
      |> Repo.all()
      |> MapSet.new()

    direct = Repo.all(from d in Geared.Outcomes.DirectDelivery, select: d.sha)

    from(e in Event,
      where: e.kind == "commit" and e.time >= ^since,
      select: %{
        session_id: e.session_id,
        agent: e.agent,
        time: e.time,
        attributes: e.attributes,
        sha: fragment("?->>'sha'", e.data),
        repo: fragment("?->>'repo'", e.data)
      }
    )
    |> Repo.all()
    |> Enum.reject(&MapSet.member?(linked, &1.sha))
    |> Enum.reject(fn c -> Enum.any?(direct, &String.starts_with?(&1, c.sha)) end)
  end

  # GitHub answers 404 or 422 for a commit that is not pushed yet.
  defp commit_prs(commit) do
    case GitHub.get("/repos/#{commit.repo}/commits/#{commit.sha}/pulls") do
      {:ok, prs} -> {:ok, Enum.map(prs, &commit_link(commit, &1))}
      {:error, {:http, status}} when status in [404, 422] -> {:ok, []}
      {:error, reason} -> {:error, commit.sha, reason}
    end
  end

  @doc "The link of an agent commit to a pull request that contains it."
  def commit_link(commit, pr) do
    url = pr["html_url"]

    %{
      source: "github",
      source_key: "commit:#{commit.sha}:#{url}:#{commit.session_id}",
      agent: commit.agent,
      name: "github.commit",
      kind: "pull_request",
      session_id: commit.session_id,
      time: commit.time,
      data: %{"url" => url, "repo" => commit.repo, "number" => pr["number"], "sha" => commit.sha},
      attributes: commit.attributes
    }
  end

  defp time(nil), do: nil

  defp time(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    DateTime.truncate(dt, :second)
  end
end
