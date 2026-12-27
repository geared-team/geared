defmodule Geared.Repo.Migrations.CreateGithubInstallations do
  use Ecto.Migration

  def change do
    create table(:github_installations, prefix: "public") do
      add :org_id, references(:organization_storage, column: :org_id, on_delete: :delete_all),
        null: false

      add :installation_id, :bigint, null: false
      add :account, :string, null: false
    end

    create unique_index(:github_installations, [:org_id], prefix: "public")
    create unique_index(:github_installations, [:installation_id], prefix: "public")
  end
end
