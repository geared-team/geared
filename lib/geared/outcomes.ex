defmodule Geared.Outcomes do
  @moduledoc """
  Links agent sessions to pull requests, and reads the outcome of each
  linked pull request from GitHub.

  A link is an activity event with kind `pull_request`, one for each
  session and pull request. Links come from two sources:

  - The output of a `gh pr create` call in a transcript (`Geared.Import`).
    Other pull request URLs in a transcript, for example of a review, do
    not count.
  - A `Geared-Session: <id>` trailer in a commit of a pull request, in the
    repositories of `GEARED_GITHUB_REPOS`.

  `sync/1` reads only the linked pull requests. A merged pull request is
  not read again. A closed one is, because it can be reopened.
  """

  import Ecto.Query
  alias Geared.{Activity, Repo}
  alias Geared.Activity.Event
  alias Geared.Outcomes.{GitHub, PullRequest}

  @trailer ~r/^Geared-Session:[ \t]*(\S+)[ \t]*$/m

  @doc """
  Reads trailers from the configured repositories, then the linked pull
  requests. Options: `days` (30), how far back to scan the repositories,
  and `repos`, which defaults to `GEARED_GITHUB_REPOS`.
  """
  def sync(opts \\ []) do
    started = System.monotonic_time(:millisecond)
    days = Keyword.get(opts, :days, 30)

    repos = Keyword.get_lazy(opts, :repos, &repos/0)
    scans = Enum.map(repos, &scan_repo(&1, days))
    links_inserted = Activity.insert(Event, Enum.flat_map(scans, &elem(&1, 0)))
    scan_errors = Enum.flat_map(scans, &elem(&1, 1))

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
      trailer_links: links_inserted,
      fetched: length(fetched),
      errors:
        scan_errors ++ for({:error, url, reason} <- results, do: {url, reason}) ++ survival_errors,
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

  @doc "The session IDs in the `Geared-Session` trailers of a commit message."
  def trailer_sessions(message) when is_binary(message) do
    @trailer |> Regex.scan(message) |> Enum.map(fn [_, id] -> id end) |> Enum.uniq()
  end

  def trailer_sessions(_message), do: []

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

  defp repos, do: Application.get_env(:geared, :github, [])[:repos] || []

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
      synced_at: DateTime.utc_now(:second)
    }
  end

  defp upsert(rows) do
    fields = rows |> List.first(%{}) |> Map.keys() |> Kernel.--([:url])

    Repo.insert_all(PullRequest, rows,
      on_conflict: {:replace, fields},
      conflict_target: :url
    )
  end

  # Pull requests updated in the last `days`, and the sessions in the
  # trailers of their commits.
  # Returns `{links, errors}`.
  defp scan_repo(repo, days) do
    since = DateTime.add(DateTime.utc_now(), -days * 86_400)

    case GitHub.get_all(
           "/repos/#{repo}/pulls",
           [state: "all", sort: "updated", direction: "desc"],
           500
         ) do
      {:ok, prs} ->
        results =
          prs
          |> Enum.filter(&(DateTime.compare(time(&1["updated_at"]), since) != :lt))
          |> Task.async_stream(&trailer_links(repo, &1), max_concurrency: 4, timeout: 120_000)
          |> Enum.map(fn {:ok, result} -> result end)

        links = for({:ok, links} <- results, do: links) |> List.flatten() |> with_agents()
        {links, for({:error, url, reason} <- results, do: {url, reason})}

      {:error, reason} ->
        {[], [{repo, reason}]}
    end
  end

  defp trailer_links(repo, pr) do
    case GitHub.get_all("/repos/#{repo}/pulls/#{pr["number"]}/commits", [], 250) do
      {:ok, commits} ->
        {:ok,
         commits
         |> Enum.flat_map(&trailer_sessions(get_in(&1, ["commit", "message"])))
         |> Enum.uniq()
         |> Enum.map(&link(&1, repo, pr))}

      {:error, reason} ->
        {:error, pr["html_url"], reason}
    end
  end

  defp link(session_id, repo, pr) do
    url = pr["html_url"]

    %{
      source: "github",
      source_key: "pr:#{url}:#{session_id}",
      name: "github.trailer",
      kind: "pull_request",
      session_id: session_id,
      time: time(pr["created_at"]) |> DateTime.add(0, :microsecond),
      data: %{"url" => url, "repo" => repo, "number" => pr["number"]},
      attributes: %{}
    }
  end

  # A trailer names a session but not the agent, so the agent comes from
  # the activity of that session.
  defp with_agents(links) do
    ids = links |> Enum.map(& &1.session_id) |> Enum.uniq()

    agents =
      from(e in Event,
        where: e.session_id in ^ids and not is_nil(e.agent),
        group_by: e.session_id,
        select: {e.session_id, max(e.agent)}
      )
      |> Repo.all()
      |> Map.new()

    Enum.map(links, &Map.put(&1, :agent, agents[&1.session_id]))
  end

  defp time(nil), do: nil

  defp time(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    DateTime.truncate(dt, :second)
  end
end
