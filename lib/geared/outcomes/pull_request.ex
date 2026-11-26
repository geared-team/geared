defmodule Geared.Outcomes.PullRequest do
  use Ecto.Schema

  schema "pull_requests" do
    field :url, :string
    field :repo, :string
    field :number, :integer
    field :title, :string
    field :state, :string
    field :draft, :boolean, default: false
    field :author, :string
    field :opened_at, :utc_datetime
    field :merged_at, :utc_datetime
    field :closed_at, :utc_datetime
    field :additions, :integer
    field :deletions, :integer
    field :changed_files, :integer
    field :merge_commit_sha, :string
    field :commit_shas, {:array, :string}, default: []
    field :commits_after_open, :integer
    field :surviving_lines, :integer
    field :survival_checked_at, :utc_datetime
    field :synced_at, :utc_datetime
    field :reviews, :integer
    field :reviewers, {:array, :string}, default: []
    field :first_review_at, :utc_datetime
    field :changes_requested, :integer
    field :merge_checks, :string
    field :reverted_at, :utc_datetime
    field :revert_sha, :string
    field :author_kind, :string, default: "agent"
    field :test_files, :boolean
    field :ci_failed, :boolean
    field :rubber_stamp, :boolean
    field :issue_keys, {:array, :string}, default: []
    field :first_session_id, :string
    field :first_agent, :string
    field :first_linked_at, :utc_datetime_usec
  end
end
