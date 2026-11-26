defmodule Geared.Repo.Migrations.PostMergeOutcomes do
  use Ecto.Migration

  def change do
    alter table(:pull_requests) do
      add :reviews, :integer
      add :reviewers, {:array, :text}, null: false, default: []
      add :first_review_at, :utc_datetime
      add :changes_requested, :integer
      # The checks on the merge commit: success, failure, pending or none.
      add :merge_checks, :text
      add :reverted_at, :utc_datetime
      add :revert_sha, :text
    end

    # Code survival measured at fixed ages after the merge, for the curve.
    create table(:pull_request_survival) do
      add :pull_request_id, references(:pull_requests, on_delete: :delete_all), null: false
      add :age_days, :integer, null: false
      add :surviving_lines, :integer, null: false
      add :checked_at, :utc_datetime, null: false
    end

    create unique_index(:pull_request_survival, [:pull_request_id, :age_days])
  end
end
