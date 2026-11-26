defmodule Geared.Repo.Migrations.PullRequestRework do
  use Ecto.Migration

  def change do
    alter table(:pull_requests) do
      # Commits that were pushed after the pull request was opened. Nil when
      # Geared read the pull request before it kept this number.
      add :commits_after_open, :integer
    end
  end
end
