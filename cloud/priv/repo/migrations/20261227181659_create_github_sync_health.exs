defmodule Geared.Repo.Migrations.CreateGithubSyncHealth do
  use Ecto.Migration

  def change do
    create table(:github_sync_health, prefix: "public", primary_key: false) do
      add :org_id, references(:organization_storage, column: :org_id, on_delete: :delete_all),
        primary_key: true

      add :outcome, :string, null: false
      add :last_success_at, :utc_datetime_usec
    end
  end
end
