defmodule Geared.SeedPullRequest do
  alias Geared.Outcomes.PullRequest

  def build(attrs, now) do
    opened = DateTime.truncate(attrs.opened_at, :second)
    synced = DateTime.truncate(now, :second)

    if DateTime.after?(opened, synced) do
      raise ArgumentError, "opened_at must be at or before the sync time"
    end

    agent? = Map.has_key?(attrs, :commit_shas)
    profile = profile(agent?)
    close = DateTime.add(opened, Enum.random(profile.close_seconds))
    roll = :rand.uniform()

    state =
      cond do
        DateTime.after?(close, synced) -> "open"
        roll < profile.merge -> "merged"
        roll < profile.close -> "closed"
        true -> "open"
      end

    closed_at = if state != "open", do: close
    cutoff = closed_at || synced
    review_at = DateTime.add(opened, Enum.random(720..72_000))
    people = attrs.reviewers -- [attrs.author]

    reviews =
      if people == [] or DateTime.after?(review_at, cutoff),
        do: 0,
        else: Enum.random([0, 1, 1, 2, 3])

    changes = if reviews > 0 and :rand.uniform() < profile.changes, do: 1, else: 0
    additions = Enum.random(profile.additions)

    # GitHub includes later commits even when no agent session produced them.
    initial = Map.get_lazy(attrs, :commit_shas, fn -> [sha()] end)
    rework = if DateTime.diff(cutoff, opened) > 60, do: Enum.random(profile.rework), else: 0
    follow_up = for _ <- 1..rework//1, do: sha()

    %PullRequest{
      url: "https://github.com/#{attrs.repo}/pull/#{attrs.number}",
      repo: attrs.repo,
      number: attrs.number,
      title: "#{profile.title} #{attrs.number}",
      author: attrs.author,
      author_kind: if(agent?, do: "agent", else: "human"),
      state: state,
      opened_at: opened,
      synced_at: synced,
      closed_at: closed_at,
      merged_at: if(state == "merged", do: close),
      merge_commit_sha: if(state == "merged", do: sha()),
      commit_shas: initial ++ follow_up,
      commits_after_open: length(follow_up),
      additions: additions,
      deletions: trunc(additions * Enum.random(profile.deletion_percent) / 100),
      changed_files: Enum.random(profile.files),
      reviews: reviews,
      reviewers: Enum.take_random(people, min(reviews, 2)),
      first_review_at: if(reviews > 0, do: review_at),
      changes_requested: changes,
      rubber_stamp: if(reviews > changes, do: :rand.uniform() < profile.stamp),
      test_files: :rand.uniform() < profile.tests,
      ci_failed: :rand.uniform() < profile.ci,
      issue_keys:
        if(:rand.uniform() < 0.7,
          do: ["#{attrs.team |> String.slice(0, 4) |> String.upcase()}-#{Enum.random(100..400)}"],
          else: []
        )
    }
  end

  defp sha, do: Base.encode16(:rand.bytes(20), case: :lower)

  defp profile(true) do
    %{
      title: "Synthetic change",
      close_seconds: 7200..288_000,
      merge: 0.74,
      close: 0.84,
      additions: 15..419,
      deletion_percent: 5..50,
      files: 1..9,
      rework: [0, 0, 0, 1, 1, 2, 3],
      tests: 0.55,
      ci: 0.3,
      stamp: 0.45,
      changes: 0.3
    }
  end

  defp profile(false) do
    %{
      title: "Synthetic human change",
      close_seconds: 10_800..432_000,
      merge: 0.8,
      close: 0.88,
      additions: 10..299,
      deletion_percent: 10..60,
      files: 1..7,
      rework: [0, 0, 1, 1, 1, 2],
      tests: 0.7,
      ci: 0.18,
      stamp: 0.25,
      changes: 0.22
    }
  end
end
