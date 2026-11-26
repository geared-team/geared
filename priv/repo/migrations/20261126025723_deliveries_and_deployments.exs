defmodule Geared.Repo.Migrations.DeliveriesAndDeployments do
  use Ecto.Migration

  def change do
    # Agent commits that reached the default branch without a pull request.
    create table(:direct_deliveries) do
      add :repo, :text, null: false
      add :sha, :text, null: false
      add :session_id, :text
      add :agent, :text
      # The committer date on the default branch.
      add :committed_at, :utc_datetime, null: false
      # The checks on the commit: success, failure, pending or none.
      add :checks, :text
      add :reverted_at, :utc_datetime
      add :revert_sha, :text
      add :synced_at, :utc_datetime, null: false
    end

    create unique_index(:direct_deliveries, [:repo, :sha])
    create index(:direct_deliveries, [:committed_at])

    # GitHub deployments to a production environment.
    create table(:deployments) do
      add :repo, :text, null: false
      add :github_id, :bigint, null: false
      add :environment, :text, null: false
      add :sha, :text, null: false
      add :created_at, :utc_datetime, null: false
      # The latest status. Nil before the first read.
      add :state, :text
      # The time of the success status. GitHub marks a deployment inactive
      # when a newer one succeeds, so the latest status is not enough.
      add :succeeded_at, :utc_datetime
      add :synced_at, :utc_datetime, null: false
    end

    create unique_index(:deployments, [:repo, :github_id])

    # What happened to each delivery in production. `sha` is the merge
    # commit of a pull request or the commit of a direct push.
    create table(:delivery_production) do
      add :repo, :text, null: false
      add :sha, :text, null: false
      # The first successful deployment that contains the delivery.
      add :deployment_id, references(:deployments, on_delete: :delete_all)
      add :reached_at, :utc_datetime
      # reverted, failed_deployment or rolled_back. Nil when it did not escape.
      add :escape, :text
      add :escaped_at, :utc_datetime
    end

    create unique_index(:delivery_production, [:repo, :sha])
  end
end
