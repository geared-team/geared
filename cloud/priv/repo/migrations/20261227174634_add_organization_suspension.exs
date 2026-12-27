defmodule Geared.Repo.Migrations.AddOrganizationSuspension do
  use Ecto.Migration

  def change do
    alter table(:organizations) do
      add :suspended_at, :utc_datetime
    end

    create table(:organization_status_changes) do
      add :org_id, references(:organizations), null: false
      add :actor, :string, null: false
      add :action, :string, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:organization_status_changes, [:org_id, :id])
  end
end
