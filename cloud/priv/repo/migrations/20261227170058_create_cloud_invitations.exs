defmodule Geared.Repo.Migrations.CreateCloudInvitations do
  use Ecto.Migration

  def change do
    create table(:cloud_invitations) do
      add :request_id, references(:cloud_access_requests), null: false
      add :token_hash, :binary, null: false
      add :sent_by, :string, null: false
      add :expires_at, :utc_datetime, null: false
      add :accepted_at, :utc_datetime
      add :revoked_at, :utc_datetime
      add :revoked_by, :string
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:cloud_invitations, [:token_hash])
    create unique_index(:cloud_invitations, [:request_id], where: "revoked_at IS NULL")
  end
end
