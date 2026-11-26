defmodule Geared.Repo.Migrations.BaselineSignalsIssueKeys do
  use Ecto.Migration

  def change do
    alter table(:pull_requests) do
      # "agent" when an agent session is linked to the pull request, else
      # "human". The sync sets it again on every run.
      add :author_kind, :text, null: false, default: "agent"
      # Nil means that Geared does not know yet.
      add :test_files, :boolean
      add :ci_failed, :boolean
      add :rubber_stamp, :boolean
      add :issue_keys, {:array, :text}, null: false, default: []
    end

    create index(:pull_requests, [:repo, :author_kind])
  end
end
