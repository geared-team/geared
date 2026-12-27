defmodule Geared.Repo.Migrations.CreateCloudAccessRequests do
  use Ecto.Migration

  def change do
    create table(:cloud_access_requests) do
      add :organization, :string, null: false
      add :email, :string, null: false
      add :requested_by, :string, null: false
      add :status, :string, null: false, default: "pending"
      add :decided_by, :string
      add :decided_at, :utc_datetime
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:cloud_access_requests, [:email, "lower(organization)"],
             name: :pending_cloud_request,
             where: "status = 'pending'"
           )

    create constraint(:cloud_access_requests, :valid_decision,
             check: """
             (status = 'pending' AND decided_by IS NULL AND decided_at IS NULL) OR
             (status IN ('approved', 'declined') AND decided_by IS NOT NULL AND decided_at IS NOT NULL)
             """
           )
  end
end
