defmodule Geared.Repo.Migrations.Outcomes do
  use Ecto.Migration

  def change do
    alter table(:imported_files) do
      add :parser_version, :integer, null: false, default: 0
    end

    create table(:pull_requests) do
      add :url, :text, null: false
      add :repo, :text, null: false
      add :number, :integer, null: false
      add :title, :text
      add :state, :text, null: false
      add :draft, :boolean, null: false, default: false
      add :author, :text
      add :opened_at, :utc_datetime
      add :merged_at, :utc_datetime
      add :closed_at, :utc_datetime
      add :additions, :integer
      add :deletions, :integer
      add :changed_files, :integer
      add :merge_commit_sha, :text
      add :commit_shas, {:array, :text}, null: false, default: []
      add :surviving_lines, :integer
      add :survival_checked_at, :utc_datetime
      add :synced_at, :utc_datetime, null: false
    end

    create unique_index(:pull_requests, [:url])
  end
end
