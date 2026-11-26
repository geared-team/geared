defmodule Geared.Outcomes.Signals do
  @moduledoc """
  Rules that read GitHub responses and make the facts that Geared keeps for
  each pull request. They are pure functions: the sync reads GitHub, and
  these rules decide what the responses mean.
  """

  @doc """
  Who made a pull request: "agent" when an agent session is linked to its
  URL, else "human". A pull request that a bot opened (for example
  Dependabot) is neither, so it gets nil and Geared does not keep it.
  """
  def author_kind(%{"html_url" => url} = pr, linked_urls) do
    cond do
      MapSet.member?(linked_urls, url) -> "agent"
      get_in(pr, ["user", "type"]) == "Bot" -> nil
      true -> "human"
    end
  end

  @test_path ~r{(^|/)(test|tests|spec|__tests__)/|_test\.|\.test\.|_spec\.}

  @doc "Whether a file path is a test file."
  def test_file?(path), do: Regex.match?(@test_path, path)

  @doc "Whether the file list of a pull request has a test file."
  def test_files?(files), do: Enum.any?(files, &test_file?(&1["filename"]))

  @doc """
  Whether a check run on the commits of a pull request failed before the
  merge, or at any time for a pull request that is not merged. A cancelled
  run does not count, because a new push cancels the runs of the earlier
  commit. Nil when the commits have no check runs.
  """
  def ci_failed?([], _merged_at), do: nil

  def ci_failed?(runs, merged_at) do
    Enum.any?(runs, fn run ->
      run["conclusion"] in ["failure", "timed_out"] and
        (merged_at == nil or before?(run["completed_at"], merged_at))
    end)
  end

  @stamp_seconds 300

  @doc """
  Whether the approval of a pull request may be a rubber stamp: an approval
  on a pull request with no review comments (no inline comments and no
  review text), or an approval at most 5 minutes after the last commit
  before it. Nil when nobody approved the pull request.
  """
  def rubber_stamp?(pr, reviews, commits) do
    approvals = Enum.filter(reviews, &(&1["state"] == "APPROVED" and &1["submitted_at"]))

    if approvals == [] do
      nil
    else
      silent? =
        (pr["review_comments"] || 0) == 0 and
          Enum.all?(reviews, &(String.trim(&1["body"] || "") == ""))

      commit_times = Enum.map(commits, &time(get_in(&1, ["commit", "committer", "date"])))
      silent? or Enum.any?(approvals, &quick?(time(&1["submitted_at"]), commit_times))
    end
  end

  defp quick?(approved, commit_times) do
    case commit_times |> Enum.filter(&(&1 && DateTime.compare(&1, approved) != :gt)) do
      [] -> false
      times -> DateTime.diff(approved, Enum.max(times, DateTime)) <= @stamp_seconds
    end
  end

  @tracker ~r/\b([A-Z][A-Z0-9]+)-(\d+)\b/
  @branch ~r{(?:^|/)([A-Za-z][A-Za-z0-9]+)-(\d+)(?=$|[-_/])}
  @full_ref ~r{(?<![\w./-])([A-Za-z0-9][\w.-]*/[\w.-]+)#(\d+)\b}
  @bare_ref ~r/(?<![\w&\/#])#(\d+)\b/
  # Names of standards that look like issue keys, for example UTF-8.
  @not_trackers ~w(UTF SHA ISO CVE RFC HTTP TLS SSL)

  @doc """
  The issue keys of a pull request, from its title, body and head branch:

  - Linear and Jira keys such as `ENG-123`. The title and the body must
    use capitals. A branch can use small letters (`eng-123-fix`), but the
    key must start a part of the branch name.
  - GitHub references such as `#12`, `fixes #12` and `owner/repo#12`. A
    bare `#12` gets the repository of the pull request.
  """
  def issue_keys(repo, title, body, branch) do
    text = "#{title}\n#{body}"

    trackers =
      Regex.scan(@tracker, text, capture: :all_but_first) ++
        Regex.scan(@branch, branch || "", capture: :all_but_first)

    tracker_keys =
      for [prefix, n] <- trackers,
          prefix = String.upcase(prefix),
          prefix not in @not_trackers,
          do: "#{prefix}-#{n}"

    refs =
      for(
        [owner_repo, n] <- Regex.scan(@full_ref, text, capture: :all_but_first),
        do: "#{owner_repo}##{n}"
      ) ++ for([n] <- Regex.scan(@bare_ref, text, capture: :all_but_first), do: "#{repo}##{n}")

    (tracker_keys ++ refs) |> Enum.uniq() |> Enum.sort()
  end

  defp before?(nil, _merged_at), do: false
  defp before?(iso, merged_at), do: DateTime.compare(time(iso), merged_at) == :lt

  defp time(nil), do: nil

  defp time(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    DateTime.truncate(dt, :second)
  end
end
