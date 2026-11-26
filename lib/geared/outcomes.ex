defmodule Geared.Outcomes do
  @moduledoc """
  Links agent sessions to pull requests, and reads the outcome of each
  linked pull request from GitHub.

  A link is an activity event with kind `pull_request`, one for each
  session and pull request. Links come from two sources:

  - The output of `gh pr create` that an agent hook sends (`Geared.Ingest.Hook`).
  - A commit that an agent hook reports. The sync asks GitHub which pull
    requests contain the commit.

  `sync/1` reads only the linked pull requests. A merged pull request is
  not read again. A closed one is, because it can be reopened.
  """

  import Ecto.Query
  alias Geared.{Activity, Repo}
  alias Geared.Activity.Event
  alias Geared.Outcomes.{GitHub, PullRequest}

  @doc """
  Finds the pull requests of agent commits, then reads the linked pull
  requests. Options: `days` (30), how old an agent commit can be.
  """
  def sync(opts \\ []) do
    started = System.monotonic_time(:millisecond)
    days = Keyword.get(opts, :days, 30)

    {commit_links, commit_errors} = commit_links(days)
    links_inserted = Activity.insert(Event, commit_links)

    done = done_urls()
    targets = Enum.reject(linked(), &MapSet.member?(done, &1["url"]))

    results =
      targets
      |> Task.async_stream(&fetch/1, max_concurrency: 4, timeout: 120_000, ordered: false)
      |> Enum.map(fn {:ok, result} -> result end)

    fetched = for {:ok, attrs} <- results, do: attrs
    upsert(fetched)
    survival_errors = measure_survival()
    Activity.broadcast("github")

    %{
      linked: length(linked()),
      commit_links: links_inserted,
      fetched: length(fetched),
      errors:
        commit_errors ++
          for({:error, url, reason} <- results, do: {url, reason}) ++ survival_errors,
      milliseconds: System.monotonic_time(:millisecond) - started
    }
  end

  @doc """
  Counts the added lines of each merged pull request that are still in the
  default branch. Git blame gives each line of a file to the commit that
  last changed it. A line survives when that commit is a commit of the pull
  request or its merge commit, which is the squash commit for a squash
  merge. A moved or reformatted line counts as removed. Each pull request
  is checked at most once a day. Returns the errors.
  """
  def measure_survival do
    yesterday = DateTime.add(DateTime.utc_now(), -86_400)

    from(p in PullRequest,
      where:
        p.state == "merged" and p.additions > 0 and
          (is_nil(p.survival_checked_at) or p.survival_checked_at < ^yesterday)
    )
    |> Repo.all()
    |> Task.async_stream(&survival/1, max_concurrency: 4, timeout: 300_000, ordered: false)
    |> Enum.flat_map(fn
      {:ok, {:ok, pr, lines}} ->
        pr
        |> Ecto.Changeset.change(
          surviving_lines: min(lines, pr.additions),
          survival_checked_at: DateTime.utc_now(:second)
        )
        |> Repo.update!()

        []

      {:ok, {:error, pr, reason}} ->
        [{pr.url, reason}]
    end)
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

  @doc """
  What the outcome numbers can show: `:no_token` without a GitHub token,
  `:no_links` when no agent pull request is linked yet, else `:ok`.
  """
  def status do
    cond do
      is_nil(Application.get_env(:geared, :github, [])[:token]) -> :no_token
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

  defp done_urls do
    from(p in PullRequest, where: p.state == "merged", select: p.url)
    |> Repo.all()
    |> MapSet.new()
  end

  defp fetch(%{"url" => url, "repo" => repo, "number" => number}) do
    with {:ok, pr} <- GitHub.get("/repos/#{repo}/pulls/#{number}"),
         {:ok, commits} <- GitHub.get_all("/repos/#{repo}/pulls/#{number}/commits", [], 250) do
      {:ok, attrs(url, repo, pr, commits)}
    else
      {:error, reason} -> {:error, url, reason}
    end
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

  defp upsert(rows) do
    fields = rows |> List.first(%{}) |> Map.keys() |> Kernel.--([:url])

    Repo.insert_all(PullRequest, rows,
      on_conflict: {:replace, fields},
      conflict_target: :url
    )
  end

  # Agent commits from the last `days` without a pull request yet, and the
  # pull requests that GitHub knows for each one. Returns `{links, errors}`.
  defp commit_links(days) do
    since = DateTime.add(DateTime.utc_now(), -days * 86_400)

    linked =
      from(e in Event,
        where: e.kind == "pull_request" and not is_nil(fragment("?->>'sha'", e.data)),
        select: fragment("?->>'sha'", e.data)
      )
      |> Repo.all()
      |> MapSet.new()

    results =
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
      |> Task.async_stream(&commit_prs/1, max_concurrency: 4, timeout: 60_000, ordered: false)
      |> Enum.map(fn {:ok, result} -> result end)

    {for({:ok, links} <- results, link <- links, do: link),
     for({:error, sha, reason} <- results, do: {sha, reason})}
  end

  # GitHub answers 404 or 422 for a commit that is not pushed yet.
  defp commit_prs(commit) do
    case GitHub.get("/repos/#{commit.repo}/commits/#{commit.sha}/pulls") do
      {:ok, prs} -> {:ok, Enum.map(prs, &commit_link(commit, &1))}
      {:error, {:http, status}} when status in [404, 422] -> {:ok, []}
      {:error, reason} -> {:error, commit.sha, reason}
    end
  end

  defp commit_link(commit, pr) do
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
