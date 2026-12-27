defmodule Geared.Repo.Migrations.CreateOrganizationAuditEvents do
  use Ecto.Migration

  def change do
    create table(:organization_audit_events) do
      add :org_id, references(:organizations, on_delete: :delete_all), null: false
      add :action, :string, null: false
      add :actor_email, :string, null: false
      add :member_email, :string
      add :previous_role, :string
      add :new_role, :string
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:organization_audit_events, [:org_id, :id])
  end
end
